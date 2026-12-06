defmodule AgentCoreTest.Scripted do
  @moduledoc false

  alias AgentCore.{Ref, Signal, Types}

  alias AgentCore.Types.{AssistantMessage, Usage}

  def create(steps, opts \\ []) do
    chunk_size = Keyword.get(opts, :chunk_size, 8)
    remaining = Ref.new(steps)
    next_id = Ref.new(0)

    fn model, _context, options, emit ->
      signal = Map.get(options, :signal)

      aborted = fn reason, message ->
        message =
          assistant(model, [], stop_reason: reason, error_message: message)

        emit.({:assistant_error, reason, message})
        message
      end

      if signal != nil and Signal.aborted?(signal) do
        aborted.(:aborted, "Operation aborted")
      else
        case Ref.get(remaining) do
          [] ->
            aborted.(:error, "Scripted provider script exhausted")

          [step | rest] ->
            Ref.put(remaining, rest)

            case step do
              :cancel ->
                aborted.(:aborted, "Operation aborted")

              {:fail, message} ->
                message =
                  assistant(model, [],
                    stop_reason: :error,
                    error_message: message
                  )

                emit.({:assistant_error, :error, message})
                message

              {:say, text} ->
                say(model, text, chunk_size, emit)

              {:call_tools, calls} ->
                call_tools(model, calls, next_id, emit)
            end
        end
      end
    end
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
      timestamp: Types.now()
    }
  end

  defp say(model, text, chunk_size, emit) do
    emit.({:assistant_start, assistant(model, [{:text, ""}])})

    length = byte_size(text)
    buffer = Ref.new("")

    loop = fn loop, offset, first ->
      if offset >= length do
        partial = assistant(model, [{:text, Ref.get(buffer)}])

        emit.({:text_end, 0, Ref.get(buffer), partial})
      else
        count = min(chunk_size, length - offset)
        delta = binary_part(text, offset, count)

        before = assistant(model, [{:text, Ref.get(buffer)}])
        Ref.put(buffer, Ref.get(buffer) <> delta)
        partial = assistant(model, [{:text, Ref.get(buffer)}])

        if first do
          emit.({:text_start, 0, before})
          emit.({:text_delta, 0, delta, partial})
        else
          emit.({:text_delta, 0, delta, partial})
        end

        loop.(loop, offset + count, false)
      end
    end

    loop.(loop, 0, true)

    final = assistant(model, [{:text, text}])
    emit.({:assistant_done, :stop, final})
    final
  end

  defp call_tools(model, calls, next_id, emit) do
    emit.({:assistant_start, assistant(model, [])})

    content = Ref.new([])

    Enum.each(calls, fn {name, arguments} ->
      Ref.update(next_id, &(&1 + 1))

      call = %Types.ToolCall{
        call_id: "call_#{Ref.get(next_id)}",
        name: name,
        arguments: arguments,
        arguments_error: nil
      }

      index = length(Ref.get(content))

      placeholder =
        assistant(
          model,
          Ref.get(content) ++ [{:tool_call, %{call | arguments: %{}}}]
        )

      emit.({:toolcall_start, index, placeholder})

      Ref.put(content, Ref.get(content) ++ [{:tool_call, call}])

      partial = assistant(model, Ref.get(content))
      emit.({:toolcall_end, index, call, partial})
    end)

    final = assistant(model, Ref.get(content), stop_reason: :tool_use)
    emit.({:assistant_done, :tool_use, final})
    final
  end
end
