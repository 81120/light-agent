defmodule AgentCore.Agent do
  @moduledoc false

  alias AgentCore.{JsonSchema, Ref, Signal, Tool, Types}

  alias AgentCore.Types.{
    AfterToolCallContext,
    AssistantMessage,
    BeforeToolCallContext,
    LlmContext,
    LoopConfig,
    StreamOptions,
    SystemMessage,
    ToolContext,
    ToolResult,
    ToolResultMessage,
    ToolResultUpdate,
    TurnContext,
    Usage
  }

  defstruct [:ref]

  defmodule PreparedCall do
    @moduledoc false
    @enforce_keys [:pc_call, :pc_tool, :pc_error, :pc_blocked, :pc_terminate]
    defstruct [:pc_call, :pc_tool, :pc_error, :pc_blocked, :pc_terminate]
  end

  defmodule ToolOutcome do
    @moduledoc false
    @enforce_keys [:oc_call, :oc_result, :oc_is_error, :oc_duration]
    defstruct [:oc_call, :oc_result, :oc_is_error, :oc_duration]
  end

  def create(opts) do
    stream_fn = Keyword.fetch!(opts, :stream_fn)
    system_prompt = Keyword.get(opts, :system_prompt, "")
    messages = Keyword.get(opts, :messages, [])

    initial_messages =
      case messages do
        [%SystemMessage{} | _] ->
          messages

        _ when system_prompt != "" ->
          [Types.system(system_prompt) | messages]

        _ ->
          messages
      end

    state = %{
      model: Keyword.get(opts, :model, Types.Model.default()),
      thinking_level: Keyword.get(opts, :thinking_level, "off"),
      tools: Keyword.get(opts, :tools, []),
      messages: initial_messages,
      system_prompt: system_prompt,
      is_streaming: false,
      streaming_message: nil,
      error_message: nil,
      convert_to_llm:
        Keyword.get(opts, :convert_to_llm, &Types.default_convert_to_llm/1),
      transform_context: Keyword.get(opts, :transform_context),
      stream_fn: stream_fn,
      get_api_key: Keyword.get(opts, :get_api_key),
      api_key: Keyword.get(opts, :api_key),
      temperature: Keyword.get(opts, :temperature),
      session_id: Keyword.get(opts, :session_id),
      before_tool_call: Keyword.get(opts, :before_tool_call),
      after_tool_call: Keyword.get(opts, :after_tool_call),
      finish_turn: Keyword.get(opts, :finish_turn),
      tool_execution: Keyword.get(opts, :tool_execution, :parallel),
      max_turns: Keyword.get(opts, :max_turns, 100),
      listeners: [],
      next_listener_id: 0,
      steering: make_queue(Keyword.get(opts, :steering_mode, :one_at_a_time)),
      follow_up: make_queue(Keyword.get(opts, :follow_up_mode, :one_at_a_time)),
      active_signal: nil
    }

    %__MODULE__{ref: Ref.new(state)}
  end

  def subscribe(agent, listener) do
    state = get_state(agent)
    id = state.next_listener_id

    put_state(agent, %{
      state
      | next_listener_id: id + 1,
        listeners: state.listeners ++ [{id, listener}]
    })

    fn ->
      update_state(agent, fn state ->
        %{
          state
          | listeners:
              Enum.reject(state.listeners, fn {lid, _} -> lid == id end)
        }
      end)
    end
  end

  def steer(agent, message), do: queue_append(agent, :steering, message)

  def follow_up(agent, message), do: queue_append(agent, :follow_up, message)

  def clear_steering_queue(agent), do: queue_clear(agent, :steering)

  def clear_follow_up_queue(agent), do: queue_clear(agent, :follow_up)

  def clear_all_queues(agent) do
    clear_steering_queue(agent)
    clear_follow_up_queue(agent)
  end

  def peek_queued_messages(agent) do
    state = get_state(agent)
    queue_peek(state.steering) ++ queue_peek(state.follow_up)
  end

  def abort(agent) do
    case get_state(agent).active_signal do
      nil -> :ok
      signal -> Signal.abort(signal)
    end
  end

  def set_steering_mode(agent, mode), do: set_queue_mode(agent, :steering, mode)

  def set_follow_up_mode(agent, mode),
    do: set_queue_mode(agent, :follow_up, mode)

  def reset(agent) do
    update_state(agent, fn state ->
      messages =
        if state.system_prompt == "" do
          []
        else
          [Types.system(state.system_prompt)]
        end

      %{state | messages: messages, streaming_message: nil, error_message: nil}
    end)

    clear_all_queues(agent)
  end

  def get_messages(agent), do: get_state(agent).messages
  def get_tools(agent), do: get_state(agent).tools
  def get_is_streaming(agent), do: get_state(agent).is_streaming
  def get_streaming_message(agent), do: get_state(agent).streaming_message
  def get_error_message(agent), do: get_state(agent).error_message

  def prompt_message(agent, message), do: run_internal(agent, [message], false)

  def prompt(agent, text), do: prompt_message(agent, Types.user(text))

  def prompt_parts(agent, parts),
    do: prompt_message(agent, Types.user_parts(parts))

  def prompt_messages(agent, messages), do: run_internal(agent, messages, false)

  def continue_(agent) do
    state = get_state(agent)

    case Enum.reverse(state.messages) do
      [] ->
        raise ArgumentError, "Cannot continue: no messages in context"

      [%AssistantMessage{} | _] ->
        queue_key =
          if queue_peek(state.steering) != [], do: :steering, else: :follow_up

        batch = drain_queue(agent, queue_key)

        if batch == [] do
          raise ArgumentError, "Cannot continue from an assistant message"
        else
          run_internal(agent, batch, false)
        end

      _ ->
        run_internal(agent, [], true)
    end
  end

  def run_agent_loop(config, context, signal, emit, prompts) do
    context_messages = Ref.new(Enum.reverse(context.messages))
    new_messages = Ref.new([])
    emit.(:agent_start)
    emit.(:turn_start)

    Enum.each(prompts, fn message ->
      add_message(context_messages, message)
      add_message(new_messages, message)
      emit_message(emit, message)
    end)

    run_loop(
      config,
      context_messages,
      new_messages,
      context.tools,
      signal,
      emit
    )

    result = snapshot(new_messages)
    emit.({:agent_end, result})
    result
  end

  def run_agent_loop_continue(config, context, signal, emit) do
    case context.messages do
      [] ->
        raise ArgumentError, "Cannot continue: no messages in context"

      messages ->
        case Enum.reverse(messages) do
          [%AssistantMessage{} | _] ->
            raise ArgumentError, "Cannot continue from an assistant message"

          _ ->
            context_messages = Ref.new(Enum.reverse(messages))
            new_messages = Ref.new([])
            emit.(:agent_start)
            emit.(:turn_start)

            run_loop(
              config,
              context_messages,
              new_messages,
              context.tools,
              signal,
              emit
            )

            result = snapshot(new_messages)
            emit.({:agent_end, result})
            result
        end
    end
  end

  defp run_loop(config, context_messages, new_messages, tools, signal, emit) do
    ls = %{
      config: config,
      context_messages: context_messages,
      new_messages: new_messages,
      tools: tools,
      signal: signal,
      emit: emit,
      pending: get_steering(config),
      explicit_continuation: false,
      turns: 0,
      stop: false,
      first: true,
      has_more: false
    }

    outer(ls)
  end

  defp outer(%{stop: true} = _ls), do: :ok

  defp outer(ls) do
    ls = %{ls | has_more: false}
    ls = while_loop(ls)

    if ls.stop do
      :ok
    else
      follow_ups = get_follow_ups(ls.config)

      cond do
        follow_ups != [] ->
          outer(%{ls | explicit_continuation: false, pending: follow_ups})

        ls.explicit_continuation ->
          outer(%{ls | explicit_continuation: false})

        true ->
          :ok
      end
    end
  end

  defp while_loop(ls) do
    if not ls.stop and (ls.first or ls.has_more or ls.pending != []) do
      ls |> loop_body() |> while_loop()
    else
      ls
    end
  end

  defp loop_body(ls) do
    is_first = ls.first
    ls = %{ls | first: false}
    if not is_first, do: ls.emit.(:turn_start)

    if ls.turns >= ls.config.max_turns do
      message =
        error_assistant_message(
          ls.config.model,
          :error,
          "Maximum number of turns (#{ls.config.max_turns}) exceeded"
        )

      append(ls, message)
      emit_message(ls.emit, message)
      ls.emit.({:turn_end, message, []})
      %{ls | stop: true}
    else
      ls = %{ls | turns: ls.turns + 1}
      queued = Enum.reverse(ls.pending)
      ls = %{ls | pending: []}

      Enum.each(queued, fn message ->
        append(ls, message)
        emit_message(ls.emit, message)
      end)

      assistant =
        stream_assistant_response(
          ls.config,
          ls.context_messages,
          ls.signal,
          ls.emit,
          ls.tools
        )

      add_message(ls.new_messages, assistant)

      if assistant.stop_reason in [:error, :aborted] do
        turn = %TurnContext{
          turn_message: assistant,
          turn_tool_results: [],
          turn_context: current_context(ls),
          turn_new_messages: snapshot(ls.new_messages)
        }

        call_finish_turn(ls, turn)
        ls.emit.({:turn_end, assistant, []})
        %{ls | stop: true}
      else
        tool_calls = Types.assistant_tool_calls(assistant.content)

        outcomes =
          cond do
            tool_calls == [] ->
              []

            assistant.stop_reason == :length ->
              fail_truncated_tool_calls(ls.emit, tool_calls)

            true ->
              execute_tool_calls(
                ls.config,
                assistant,
                current_context(ls),
                ls.signal,
                ls.emit,
                tool_calls
              )
          end

        batch_terminate =
          outcomes != [] and Enum.all?(outcomes, & &1.oc_result.terminate)

        tool_results = Enum.map(outcomes, &tool_result_message_of_outcome/1)

        Enum.each(tool_results, fn result ->
          append(ls, result)
          emit_message(ls.emit, result)
        end)

        turn = %TurnContext{
          turn_message: assistant,
          turn_tool_results: tool_results,
          turn_context: current_context(ls),
          turn_new_messages: snapshot(ls.new_messages)
        }

        decision = call_finish_turn(ls, turn)
        ls.emit.({:turn_end, assistant, tool_results})

        case decision do
          :end ->
            %{ls | stop: true}

          _ ->
            explicit_continuation = decision == :continue
            pending = get_steering(ls.config)
            more = not batch_terminate and outcomes != []

            explicit_continuation =
              if more or pending != [], do: false, else: explicit_continuation

            %{
              ls
              | explicit_continuation: explicit_continuation,
                pending: pending,
                has_more: more
            }
        end
      end
    end
  end

  defp get_steering(config) do
    case config.get_steering_messages do
      nil -> []
      get -> get.()
    end
  end

  defp get_follow_ups(config) do
    case config.get_follow_up_messages do
      nil -> []
      get -> get.()
    end
  end

  defp call_finish_turn(ls, turn) do
    case ls.config.finish_turn do
      nil -> nil
      finish -> finish.(turn, ls.signal)
    end
  end

  defp add_message(cell, message), do: Ref.update(cell, &[message | &1])

  defp replace_head(cell, value) do
    Ref.update(cell, fn
      [_ | rest] -> [value | rest]
      [] -> [value]
    end)
  end

  defp snapshot(cell), do: cell |> Ref.get() |> Enum.reverse()

  defp append(ls, message) do
    add_message(ls.context_messages, message)
    add_message(ls.new_messages, message)
  end

  defp current_context(ls) do
    %LlmContext{messages: snapshot(ls.context_messages), tools: ls.tools}
  end

  defp emit_message(emit, message) do
    emit.({:message_start, message})
    emit.({:message_end, message})
  end

  defp error_assistant_message(model, reason, message) do
    %AssistantMessage{
      content: [],
      api: model.api,
      provider: model.provider,
      model: model.model_id,
      usage: Usage.empty(),
      stop_reason: reason,
      error_message: message,
      timestamp: Types.now()
    }
  end

  defp partial_of_event({:assistant_start, message}), do: message
  defp partial_of_event({:text_start, _idx, partial}), do: partial
  defp partial_of_event({:text_delta, _idx, _delta, partial}), do: partial
  defp partial_of_event({:text_end, _idx, _content, partial}), do: partial
  defp partial_of_event({:thinking_start, _idx, partial}), do: partial
  defp partial_of_event({:thinking_delta, _idx, _delta, partial}), do: partial
  defp partial_of_event({:thinking_end, _idx, _content, partial}), do: partial
  defp partial_of_event({:toolcall_start, _idx, partial}), do: partial
  defp partial_of_event({:toolcall_delta, _idx, _delta, partial}), do: partial
  defp partial_of_event({:toolcall_end, _idx, _tool_call, partial}), do: partial
  defp partial_of_event(_event), do: nil

  defp stream_assistant_response(config, context_messages, signal, emit, tools) do
    if Signal.aborted?(signal) do
      message =
        error_assistant_message(config.model, :aborted, "Operation aborted")

      add_message(context_messages, message)
      emit.({:message_start, message})
      emit.({:message_end, message})
      message
    else
      transcript = snapshot(context_messages)

      transcript =
        case config.transform_context do
          nil -> transcript
          transform -> transform.(transcript, signal)
        end

      llm_messages = config.convert_to_llm.(transcript)
      partial = Ref.new(nil)

      on_event = fn event ->
        case event do
          {:assistant_done, _, _} ->
            :ok

          {:assistant_error, _, _} ->
            :ok

          _ ->
            case partial_of_event(event) do
              nil ->
                :ok

              message ->
                case Ref.get(partial) do
                  nil ->
                    add_message(context_messages, message)
                    emit.({:message_start, message})

                  _ ->
                    replace_head(context_messages, message)
                    emit.({:message_update, message, event})
                end

                Ref.put(partial, message)
            end
        end
      end

      final =
        try do
          config.stream_fn.(
            config.model,
            %LlmContext{messages: llm_messages, tools: tools},
            %{config.stream_options | signal: signal},
            on_event
          )
        rescue
          error ->
            reason = if Signal.aborted?(signal), do: :aborted, else: :error

            error_assistant_message(
              config.model,
              reason,
              Exception.message(error)
            )
        end

      case Ref.get(partial) do
        nil ->
          add_message(context_messages, final)
          emit.({:message_start, final})

        _ ->
          replace_head(context_messages, final)
      end

      emit.({:message_end, final})
      final
    end
  end

  defp prepare_tool_call(config, assistant_message, context, signal, call) do
    error = fn message ->
      %PreparedCall{
        pc_call: call,
        pc_tool: nil,
        pc_error: message,
        pc_blocked: false,
        pc_terminate: false
      }
    end

    cond do
      not is_nil(call.arguments_error) ->
        error.("Invalid tool call arguments: " <> call.arguments_error)

      true ->
        case Enum.find(context.tools, &(&1.name == call.name)) do
          nil ->
            error.("Tool #{inspect(call.name)} not found")

          tool ->
            case JsonSchema.validate_arguments(tool, call.arguments) do
              {:error, message} ->
                error.(message)

              :ok ->
                case config.before_tool_call do
                  nil ->
                    %PreparedCall{
                      pc_call: call,
                      pc_tool: tool,
                      pc_error: nil,
                      pc_blocked: false,
                      pc_terminate: false
                    }

                  hook ->
                    result =
                      hook.(
                        %BeforeToolCallContext{
                          bt_assistant: assistant_message,
                          bt_call: call,
                          bt_args: call.arguments,
                          bt_context: context
                        },
                        signal
                      )

                    if Signal.aborted?(signal) do
                      error.("Operation aborted")
                    else
                      case result do
                        %{block: true} = blocked ->
                          %PreparedCall{
                            pc_call: call,
                            pc_tool: tool,
                            pc_error:
                              case blocked.block_reason do
                                nil -> "Tool execution was blocked"
                                reason -> reason
                              end,
                            pc_blocked: true,
                            pc_terminate: blocked.block_terminate
                          }

                        _ ->
                          %PreparedCall{
                            pc_call: call,
                            pc_tool: tool,
                            pc_error: nil,
                            pc_blocked: false,
                            pc_terminate: false
                          }
                      end
                    end
                end
            end
        end
    end
  end

  defp apply_after_tool_call(
         config,
         assistant_message,
         context,
         signal,
         call,
         result,
         is_error
       ) do
    case config.after_tool_call do
      nil ->
        result

      hook ->
        case hook.(
               %AfterToolCallContext{
                 at_assistant: assistant_message,
                 at_call: call,
                 at_args: call.arguments,
                 at_result: result,
                 at_is_error: is_error,
                 at_context: context
               },
               signal
             ) do
          nil ->
            result

          update ->
            %ToolResultUpdate{
              u_content: update_content,
              u_details: update_details,
              u_structured_content: update_structured,
              u_is_error: update_is_error,
              u_terminate: update_terminate
            } = update

            result_parts =
              case update_content do
                nil -> result.result_parts
                parts -> parts
              end

            structured_content =
              case {update_structured, update_content} do
                {value, _} when not is_nil(value) -> value
                {nil, parts} when not is_nil(parts) -> nil
                {nil, nil} -> result.structured_content
              end

            %ToolResult{
              result_parts: result_parts,
              result_details:
                case update_details do
                  nil -> result.result_details
                  details -> details
                end,
              structured_content: structured_content,
              result_is_error:
                case update_is_error do
                  nil -> result.result_is_error
                  value -> value
                end,
              terminate:
                case update_terminate do
                  nil -> result.terminate
                  value -> value
                end
            }
        end
    end
  end

  defp blocked_reason(prepared) do
    case {prepared.pc_error, prepared.pc_blocked} do
      {message, _} when not is_nil(message) -> message
      {nil, true} -> "Tool execution was blocked"
      {nil, false} -> "Tool execution failed"
    end
  end

  defp run_prepared(config, assistant_message, context, signal, emit, prepared) do
    call = prepared.pc_call

    cond do
      not is_nil(prepared.pc_error) or prepared.pc_blocked ->
        reason = blocked_reason(prepared)

        result = %ToolResult{
          result_parts: [{:text, %{text: reason}}],
          result_details: nil,
          structured_content: nil,
          result_is_error: true,
          terminate: prepared.pc_terminate
        }

        outcome(result, call, nil)

      Signal.aborted?(signal) ->
        outcome(Types.tool_text("Operation aborted", is_error: true), call, nil)

      is_nil(prepared.pc_tool) ->
        outcome(
          Types.tool_text(blocked_reason(prepared), is_error: true),
          call,
          nil
        )

      true ->
        tool = prepared.pc_tool

        on_update = fn result ->
          emit.(
            {:tool_execution_update, call.call_id, call.name, call.arguments,
             result}
          )
        end

        started = Types.now()

        executed =
          try do
            tool.execute.(%ToolContext{
              tool_call_id: call.call_id,
              args: call.arguments,
              signal: signal,
              on_update: on_update
            })
          rescue
            error -> Types.tool_text(Exception.message(error), is_error: true)
          end

        duration = Types.now() - started

        executed =
          apply_after_tool_call(
            config,
            assistant_message,
            context,
            signal,
            call,
            executed,
            executed.result_is_error
          )

        outcome(executed, call, duration)
    end
  end

  defp outcome(result, call, duration) do
    %ToolOutcome{
      oc_call: call,
      oc_result: result,
      oc_is_error: result.result_is_error,
      oc_duration: duration
    }
  end

  defp emit_execution_end(emit, outcome) do
    call = outcome.oc_call

    emit.(
      {:tool_execution_end, call.call_id, call.name, outcome.oc_result,
       outcome.oc_is_error, outcome.oc_duration}
    )
  end

  defp execute_prepared(
         config,
         assistant_message,
         context,
         signal,
         emit,
         prepared
       ) do
    call = prepared.pc_call
    emit.({:tool_execution_start, call.call_id, call.name, call.arguments})

    outcome =
      run_prepared(config, assistant_message, context, signal, emit, prepared)

    emit_execution_end(emit, outcome)
    outcome
  end

  defp execute_tool_calls(
         config,
         assistant_message,
         context,
         signal,
         emit,
         tool_calls
       ) do
    preps =
      Enum.map(
        tool_calls,
        &prepare_tool_call(config, assistant_message, context, signal, &1)
      )

    force_sequential =
      Enum.any?(preps, fn prepared ->
        case prepared.pc_tool do
          %Tool{execution_mode: :sequential} -> true
          _ -> false
        end
      end)

    cond do
      config.tool_execution == :sequential ->
        Enum.map(
          preps,
          &execute_prepared(
            config,
            assistant_message,
            context,
            signal,
            emit,
            &1
          )
        )

      force_sequential ->
        Enum.map(
          preps,
          &execute_prepared(
            config,
            assistant_message,
            context,
            signal,
            emit,
            &1
          )
        )

      true ->
        run_parallel(config, assistant_message, context, signal, emit, preps)
    end
  end

  defp run_parallel(config, assistant_message, context, signal, emit, preps) do
    parent = self()

    Enum.each(preps, fn prepared ->
      call = prepared.pc_call
      emit.({:tool_execution_start, call.call_id, call.name, call.arguments})
    end)

    count = length(preps)

    preps
    |> Enum.with_index()
    |> Enum.each(fn {prepared, index} ->
      {:ok, _pid} =
        Task.start(fn ->
          outcome =
            run_prepared(
              config,
              assistant_message,
              context,
              signal,
              fn event -> send(parent, {:tool_event, event}) end,
              prepared
            )

          send(parent, {:tool_done, index, outcome})
        end)
    end)

    outcomes = collect_outcomes(count, emit, %{})

    Enum.map(0..(count - 1), &Map.fetch!(outcomes, &1))
  end

  defp collect_outcomes(0, _emit, outcomes), do: outcomes

  defp collect_outcomes(remaining, emit, outcomes) do
    receive do
      {:tool_event, event} ->
        emit.(event)
        collect_outcomes(remaining, emit, outcomes)

      {:tool_done, index, outcome} ->
        emit_execution_end(emit, outcome)
        collect_outcomes(remaining - 1, emit, Map.put(outcomes, index, outcome))
    end
  end

  defp fail_truncated_tool_calls(emit, tool_calls) do
    Enum.map(tool_calls, fn call ->
      emit.({:tool_execution_start, call.call_id, call.name, call.arguments})

      result =
        Types.tool_text(
          "Tool call #{inspect(call.name)} was not executed: the response hit the " <>
            "output token limit, so its arguments may be truncated. Re-issue the " <>
            "tool call with complete arguments.",
          is_error: true
        )

      emit.({:tool_execution_end, call.call_id, call.name, result, true, nil})

      %ToolOutcome{
        oc_call: call,
        oc_result: result,
        oc_is_error: true,
        oc_duration: nil
      }
    end)
  end

  defp tool_result_message_of_outcome(outcome) do
    %ToolResultMessage{
      tool_call_id: outcome.oc_call.call_id,
      tool_name: outcome.oc_call.name,
      content: outcome.oc_result.result_parts,
      details: outcome.oc_result.result_details,
      is_error: outcome.oc_is_error,
      timestamp: Types.now(),
      duration_ms: outcome.oc_duration
    }
  end

  defp make_queue(mode), do: %{items: [], mode: mode}

  defp queue_peek(%{items: items, mode: :all}), do: items
  defp queue_peek(%{items: [], mode: :one_at_a_time}), do: []
  defp queue_peek(%{items: [first | _], mode: :one_at_a_time}), do: [first]

  defp queue_drain(queue) do
    drained = queue_peek(queue)
    {drained, %{queue | items: Enum.drop(queue.items, length(drained))}}
  end

  defp queue_append(agent, key, message) do
    update_state(agent, fn state ->
      queue = Map.fetch!(state, key)
      %{state | key => %{queue | items: queue.items ++ [message]}}
    end)
  end

  defp queue_clear(agent, key) do
    update_state(agent, fn state ->
      queue = Map.fetch!(state, key)
      %{state | key => %{queue | items: []}}
    end)
  end

  defp set_queue_mode(agent, key, mode) do
    update_state(agent, fn state ->
      queue = Map.fetch!(state, key)
      %{state | key => %{queue | mode: mode}}
    end)
  end

  defp drain_queue(agent, key) do
    get_and_update_state(agent, fn state ->
      queue = Map.fetch!(state, key)
      {drained, queue} = queue_drain(queue)
      {drained, %{state | key => queue}}
    end)
  end

  defp update_state_from_event(
         agent,
         {:message_start, %AssistantMessage{} = message}
       ) do
    update_state(agent, fn state -> %{state | streaming_message: message} end)
  end

  defp update_state_from_event(
         agent,
         {:message_update, %AssistantMessage{} = message, _event}
       ) do
    update_state(agent, fn state -> %{state | streaming_message: message} end)
  end

  defp update_state_from_event(
         agent,
         {:message_end, %AssistantMessage{} = message}
       ) do
    update_state(agent, fn state ->
      error_message =
        case message.stop_reason do
          :aborted ->
            case message.error_message do
              nil -> "Operation aborted"
              m -> m
            end

          :error ->
            case message.error_message do
              nil -> "Model request failed"
              m -> m
            end

          _ ->
            state.error_message
        end

      %{
        state
        | streaming_message: nil,
          error_message: error_message,
          messages: state.messages ++ [message]
      }
    end)
  end

  defp update_state_from_event(agent, {:message_end, message}) do
    update_state(agent, fn state ->
      %{state | messages: state.messages ++ [message]}
    end)
  end

  defp update_state_from_event(agent, :agent_start) do
    update_state(agent, fn state -> %{state | error_message: nil} end)
  end

  defp update_state_from_event(_agent, _event), do: :ok

  defp emit(agent, event) do
    update_state_from_event(agent, event)

    agent
    |> get_state()
    |> Map.fetch!(:listeners)
    |> Enum.each(fn {_id, listener} -> listener.(event) end)
  end

  defp config_of_agent(agent) do
    state = get_state(agent)

    %LoopConfig{
      model: state.model,
      stream_fn: state.stream_fn,
      stream_options: StreamOptions.default(),
      convert_to_llm: state.convert_to_llm,
      transform_context: state.transform_context,
      before_tool_call: state.before_tool_call,
      after_tool_call: state.after_tool_call,
      finish_turn: state.finish_turn,
      get_steering_messages: fn -> drain_queue(agent, :steering) end,
      get_follow_up_messages: fn -> drain_queue(agent, :follow_up) end,
      tool_execution: state.tool_execution,
      max_turns: state.max_turns
    }
  end

  defp run_internal(agent, prompts, continue) do
    state = get_state(agent)

    if state.is_streaming do
      raise ArgumentError, "Agent is already streaming"
    end

    update_state(agent, fn state -> %{state | is_streaming: true} end)

    signal = Signal.create()
    update_state(agent, fn state -> %{state | active_signal: signal} end)

    finish = fn ->
      update_state(agent, fn state ->
        %{
          state
          | is_streaming: false,
            active_signal: nil,
            streaming_message: nil
        }
      end)
    end

    state = get_state(agent)

    api_key =
      case state.get_api_key do
        nil -> state.api_key
        get -> get.(state.model.provider)
      end

    stream_options = %StreamOptions{
      api_key: api_key,
      temperature: state.temperature,
      max_tokens_override:
        if state.model.max_tokens > 0 do
          state.model.max_tokens
        else
          nil
        end,
      session_id: state.session_id,
      signal: signal
    }

    config = %LoopConfig{
      config_of_agent(agent)
      | stream_options: stream_options
    }

    context = %LlmContext{
      messages: get_state(agent).messages,
      tools: get_state(agent).tools
    }

    try do
      if continue do
        run_agent_loop_continue(config, context, signal, &emit(agent, &1))
      else
        run_agent_loop(config, context, signal, &emit(agent, &1), prompts)
      end
    rescue
      error ->
        finish.()
        reraise error, __STACKTRACE__
    end

    finish.()
  end

  defp get_state(agent), do: Ref.get(agent.ref)

  defp put_state(agent, state), do: Ref.put(agent.ref, state)

  defp update_state(agent, fun) do
    put_state(agent, fun.(get_state(agent)))
    :ok
  end

  defp get_and_update_state(agent, fun) do
    {result, state} = fun.(get_state(agent))
    put_state(agent, state)
    result
  end
end
