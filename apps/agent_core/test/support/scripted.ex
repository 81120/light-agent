defmodule AgentCoreTest.Scripted do
  @moduledoc false

  use GenServer

  alias AgentCore.{Message, Signal}
  alias AgentCore.Message.{AssistantMessage, Usage}

  def start_link(steps, opts \\ []) do
    chunk_size = Keyword.get(opts, :chunk_size, 8)

    {:ok, pid} =
      GenServer.start_link(__MODULE__, %{
        steps: steps,
        chunk_size: chunk_size,
        next_id: 0
      })

    {:ok, stream_fn(pid)}
  end

  defp stream_fn(pid) do
    fn model, context, options, emit ->
      GenServer.call(pid, {:stream, model, context, options, emit})
    end
  end

  @impl true
  def init(state), do: {:ok, state}

  @impl true
  def handle_call({:stream, model, _context, options, emit}, _from, state) do
    signal = Map.get(options, :signal)

    cond do
      not is_nil(signal) and Signal.aborted?(signal) ->
        message = aborted(model, emit)
        {:reply, message, state}

      state.steps == [] ->
        message = failed(model, "Scripted provider script exhausted", emit)
        {:reply, message, state}

      true ->
        [step | rest] = state.steps

        {message, next_id} =
          case step do
            :cancel ->
              {aborted(model, emit), state.next_id}

            {:fail, message} ->
              {failed(model, message, emit), state.next_id}

            {:say, text} ->
              {say(model, text, state.chunk_size, emit), state.next_id}

            {:call_tools, calls} ->
              call_tools(model, calls, state.next_id, emit)
          end

        {:reply, message, %{state | steps: rest, next_id: next_id}}
    end
  end

  defp aborted(model, emit) do
    message =
      assistant(model, [],
        stop_reason: :aborted,
        error_message: "Operation aborted"
      )

    emit.({:assistant_error, :aborted, message})
    message
  end

  defp failed(model, message, emit) do
    message =
      assistant(model, [],
        stop_reason: :error,
        error_message: message
      )

    emit.({:assistant_error, :error, message})
    message
  end

  defp assistant(model, content, opts \\ []) do
    %AssistantMessage{
      content: content,
      api: model.api,
      provider: model.provider,
      model: model.model_id,
      usage: Usage.empty(),
      stop_reason: Keyword.get(opts, :stop_reason, :stop),
      error_message: Keyword.get(opts, :error_message),
      timestamp: Message.now()
    }
  end

  defp say(model, text, chunk_size, emit) do
    emit.({:assistant_start, assistant(model, [{:text, ""}])})

    buffer = stream_text(model, text, chunk_size, 0, "", emit)
    emit.({:text_end, 0, buffer, assistant(model, [{:text, buffer}])})

    final = assistant(model, [{:text, text}])
    emit.({:assistant_done, :stop, final})
    final
  end

  defp stream_text(_model, text, _chunk_size, offset, buffer, _emit)
       when offset >= byte_size(text),
       do: buffer

  defp stream_text(model, text, chunk_size, offset, buffer, emit) do
    count = min(chunk_size, byte_size(text) - offset)
    delta = binary_part(text, offset, count)

    if offset == 0 do
      emit.({:text_start, 0, assistant(model, [{:text, buffer}])})
    end

    buffer = buffer <> delta
    emit.({:text_delta, 0, delta, assistant(model, [{:text, buffer}])})

    stream_text(model, text, chunk_size, offset + count, buffer, emit)
  end

  defp call_tools(model, calls, next_id, emit) do
    emit.({:assistant_start, assistant(model, [])})

    {content, next_id} =
      Enum.reduce(calls, {[], next_id}, fn {name, arguments},
                                           {content, next_id} ->
        next_id = next_id + 1

        call = %Message.ToolCall{
          call_id: "call_#{next_id}",
          name: name,
          arguments: arguments,
          arguments_error: nil
        }

        index = length(content)

        placeholder =
          assistant(model, content ++ [{:tool_call, %{call | arguments: %{}}}])

        emit.({:toolcall_start, index, placeholder})

        content = content ++ [{:tool_call, call}]
        emit.({:toolcall_end, index, call, assistant(model, content)})

        {content, next_id}
      end)

    final = assistant(model, content, stop_reason: :tool_use)
    emit.({:assistant_done, :tool_use, final})
    {final, next_id}
  end
end
