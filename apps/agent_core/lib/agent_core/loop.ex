defmodule AgentCore.Loop do
  @moduledoc false

  alias AgentCore.{LlmContext, Message, Signal, ToolRunner}
  alias AgentCore.Hooks.TurnContext
  alias AgentCore.Message.{AssistantMessage, Usage}

  defmodule Config do
    @moduledoc false

    @enforce_keys [
      :model,
      :stream_fn,
      :stream_options,
      :convert_to_llm,
      :transform_context,
      :before_tool_call,
      :after_tool_call,
      :finish_turn,
      :drain_steering,
      :drain_follow_up,
      :tool_execution,
      :max_turns
    ]

    defstruct @enforce_keys
  end

  defmodule State do
    @moduledoc false

    defstruct [
      :config,
      :agent,
      :context,
      :new_messages,
      :tools,
      :signal,
      :emit,
      :pending,
      :explicit_continuation,
      :turns,
      :stop,
      :first,
      :has_more
    ]
  end

  def partial({:assistant_start, message}), do: message
  def partial({:text_start, _index, partial}), do: partial
  def partial({:text_delta, _index, _delta, partial}), do: partial
  def partial({:text_end, _index, _content, partial}), do: partial
  def partial({:thinking_start, _index, partial}), do: partial
  def partial({:thinking_delta, _index, _delta, partial}), do: partial
  def partial({:thinking_end, _index, _content, partial}), do: partial
  def partial({:toolcall_start, _index, partial}), do: partial
  def partial({:toolcall_delta, _index, _delta, partial}), do: partial
  def partial({:toolcall_end, _index, _tool_call, partial}), do: partial
  def partial(_event), do: nil

  def run(
        %Config{} = config,
        agent,
        %LlmContext{} = context,
        signal,
        emit,
        prompts
      ) do
    state = %State{
      config: config,
      agent: agent,
      context: Enum.reverse(context.messages),
      new_messages: [],
      tools: context.tools,
      signal: signal,
      emit: emit,
      pending: drain(config.drain_steering),
      explicit_continuation: false,
      turns: 0,
      stop: false,
      first: true,
      has_more: false
    }

    emit.(:agent_start)
    emit.(:turn_start)
    state = emit_all(state, prompts)
    state = turn_loop(state)
    result = Enum.reverse(state.new_messages)
    emit.({:agent_end, result})
    result
  end

  defp turn_loop(%{stop: true} = state), do: state

  defp turn_loop(state) do
    state = while_loop(%{state | has_more: false})

    if state.stop do
      state
    else
      follow_ups = drain(state.config.drain_follow_up)

      cond do
        follow_ups != [] ->
          turn_loop(%{
            state
            | explicit_continuation: false,
              pending: follow_ups
          })

        state.explicit_continuation ->
          turn_loop(%{state | explicit_continuation: false})

        true ->
          state
      end
    end
  end

  defp while_loop(%{stop: true} = state), do: state

  defp while_loop(%{first: false, has_more: false, pending: []} = state),
    do: state

  defp while_loop(state), do: state |> loop_body() |> while_loop()

  defp loop_body(state) do
    first = state.first
    state = %{state | first: false}
    unless first, do: state.emit.(:turn_start)

    if state.turns >= state.config.max_turns do
      message =
        error_assistant(
          state.config.model,
          :error,
          "Maximum number of turns (#{state.config.max_turns}) exceeded"
        )

      state = append(state, message)
      state = emit_message(state, message)
      state.emit.({:turn_end, message, []})
      %{state | stop: true}
    else
      state = %{state | turns: state.turns + 1}
      queued = Enum.reverse(state.pending)
      state = %{state | pending: []}
      state = emit_all(state, queued)

      {state, assistant} = stream_assistant(state)
      state = %{state | new_messages: [assistant | state.new_messages]}

      if assistant.stop_reason in [:error, :aborted] do
        turn = %TurnContext{
          message: assistant,
          tool_results: [],
          context: current_context(state),
          new_messages: Enum.reverse(state.new_messages)
        }

        finish_turn(state, turn)
        state.emit.({:turn_end, assistant, []})
        %{state | stop: true}
      else
        tool_calls = Message.tool_calls(assistant.content)

        outcomes =
          cond do
            tool_calls == [] ->
              []

            assistant.stop_reason == :length ->
              ToolRunner.fail_truncated(state.emit, tool_calls)

            true ->
              ToolRunner.execute(
                state.config,
                assistant,
                current_context(state),
                state.signal,
                state.emit,
                tool_calls
              )
          end

        batch_terminate? =
          outcomes != [] and Enum.all?(outcomes, & &1.result.terminate)

        tool_results = Enum.map(outcomes, &result_message/1)
        state = emit_all(state, tool_results)

        turn = %TurnContext{
          message: assistant,
          tool_results: tool_results,
          context: current_context(state),
          new_messages: Enum.reverse(state.new_messages)
        }

        decision = finish_turn(state, turn)
        state.emit.({:turn_end, assistant, tool_results})

        case decision do
          :end ->
            %{state | stop: true}

          _other ->
            explicit_continuation = decision == :continue
            pending = drain(state.config.drain_steering)
            has_more = not batch_terminate? and outcomes != []

            explicit_continuation =
              if has_more or pending != [] do
                false
              else
                explicit_continuation
              end

            %{
              state
              | explicit_continuation: explicit_continuation,
                pending: pending,
                has_more: has_more
            }
        end
      end
    end
  end

  defp stream_assistant(state) do
    config = state.config

    if Signal.aborted?(state.signal) do
      message = error_assistant(config.model, :aborted, "Operation aborted")
      state = %{state | context: [message | state.context]}
      state.emit.({:message_start, message})
      state.emit.({:message_end, message})
      {state, message}
    else
      transcript = Enum.reverse(state.context)

      transcript =
        case config.transform_context do
          nil -> transcript
          transform -> transform.(transcript, state.signal)
        end

      llm_messages = config.convert_to_llm.(transcript)
      loop_pid = self()

      on_event = fn event ->
        send(state.agent, {:stream_event, event})
        send(loop_pid, {:stream_event, event})
      end

      final =
        try do
          config.stream_fn.(
            config.model,
            %LlmContext{messages: llm_messages, tools: state.tools},
            config.stream_options,
            on_event
          )
        rescue
          error ->
            reason =
              if Signal.aborted?(state.signal), do: :aborted, else: :error

            error_assistant(config.model, reason, Exception.message(error))
        end

      state = %{state | context: [final | state.context]}

      unless partial_emitted?() do
        state.emit.({:message_start, final})
      end

      state.emit.({:message_end, final})
      {state, final}
    end
  end

  defp partial_emitted?(seen \\ false) do
    receive do
      {:stream_event, event} ->
        partial_emitted?(seen or partial(event) != nil)
    after
      0 -> seen
    end
  end

  defp finish_turn(state, turn) do
    case state.config.finish_turn do
      nil -> nil
      finish -> finish.(turn, state.signal)
    end
  end

  defp current_context(state) do
    %LlmContext{messages: Enum.reverse(state.context), tools: state.tools}
  end

  defp emit_all(state, messages) do
    Enum.reduce(messages, state, fn message, state ->
      state = append(state, message)
      state = emit_message(state, message)
      state
    end)
  end

  defp emit_message(state, message) do
    state.emit.({:message_start, message})
    state.emit.({:message_end, message})
    state
  end

  defp append(state, message) do
    %{
      state
      | context: [message | state.context],
        new_messages: [message | state.new_messages]
    }
  end

  defp drain(nil), do: []
  defp drain(fun), do: fun.()

  defp result_message(%ToolRunner.Outcome{} = outcome) do
    %Message.ToolResultMessage{
      tool_call_id: outcome.call.call_id,
      tool_name: outcome.call.name,
      content: outcome.result.parts,
      details: outcome.result.details,
      is_error: outcome.is_error,
      timestamp: Message.now(),
      duration_ms: outcome.duration_ms
    }
  end

  defp error_assistant(model, reason, message) do
    %AssistantMessage{
      content: [],
      api: model.api,
      provider: model.provider,
      model: model.model_id,
      usage: Usage.empty(),
      stop_reason: reason,
      error_message: message,
      timestamp: Message.now()
    }
  end
end
