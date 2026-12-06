defmodule AgentCore.ToolRunner do
  @moduledoc false

  alias AgentCore.{JsonSchema, Signal, Tool}

  alias AgentCore.Hooks.{
    AfterToolCallContext,
    BeforeToolCallContext,
    ToolResultUpdate
  }

  defmodule Prepared do
    @moduledoc false
    defstruct [:call, :tool, :error, :blocked, :terminate]
  end

  defmodule Outcome do
    @moduledoc false
    defstruct [:call, :result, :is_error, :duration_ms]
  end

  def execute(config, assistant, context, signal, emit, tool_calls) do
    prepared =
      Enum.map(tool_calls, &prepare(config, assistant, context, signal, &1))

    force_sequential? =
      Enum.any?(prepared, fn item ->
        case item.tool do
          %Tool{execution_mode: :sequential} -> true
          _ -> false
        end
      end)

    if config.tool_execution == :sequential or force_sequential? do
      sequential(config, assistant, context, signal, emit, prepared)
    else
      parallel(config, assistant, context, signal, emit, prepared)
    end
  end

  def fail_truncated(emit, tool_calls) do
    Enum.map(tool_calls, fn call ->
      emit.({:tool_execution_start, call.call_id, call.name, call.arguments})

      result =
        Tool.text(
          "Tool call #{inspect(call.name)} was not executed: the response " <>
            "hit the output token limit, so its arguments may be truncated. " <>
            "Re-issue the tool call with complete arguments.",
          is_error: true
        )

      emit.({:tool_execution_end, call.call_id, call.name, result, true, nil})

      %Outcome{call: call, result: result, is_error: true, duration_ms: nil}
    end)
  end

  defp sequential(config, assistant, context, signal, emit, prepared) do
    Enum.map(prepared, fn item ->
      emit.(
        {:tool_execution_start, item.call.call_id, item.call.name,
         item.call.arguments}
      )

      outcome = run(config, assistant, context, signal, emit, item)

      emit_end(emit, outcome)
      outcome
    end)
  end

  defp parallel(config, assistant, context, signal, emit, prepared) do
    parent = self()

    Enum.each(prepared, fn item ->
      emit.(
        {:tool_execution_start, item.call.call_id, item.call.name,
         item.call.arguments}
      )
    end)

    watched =
      prepared
      |> Enum.with_index()
      |> Enum.map(fn {item, index} ->
        {:ok, pid} =
          Task.Supervisor.start_child(AgentCore.TaskSup, fn ->
            outcome =
              run(
                config,
                assistant,
                context,
                signal,
                fn event -> send(parent, {:tool_event, event}) end,
                item
              )

            send(parent, {:tool_done, index, outcome})
          end)

        %{index: index, call: item.call, monitor: Process.monitor(pid)}
      end)

    outcomes = collect(watched, %{}, emit)
    Enum.map(0..(length(prepared) - 1), &Map.fetch!(outcomes, &1))
  end

  defp collect([], outcomes, _emit), do: outcomes

  defp collect(watched, outcomes, emit) do
    receive do
      {:tool_event, event} ->
        emit.(event)
        collect(watched, outcomes, emit)

      {:tool_done, index, outcome} ->
        entry = Enum.find(watched, &(&1.index == index))
        Process.demonitor(entry.monitor, [:flush])
        emit_end(emit, outcome)

        collect(
          List.delete(watched, entry),
          Map.put(outcomes, index, outcome),
          emit
        )

      {:DOWN, ref, :process, _pid, reason} ->
        entry = Enum.find(watched, &(&1.monitor == ref))
        outcome = crashed_outcome(entry, reason)
        emit_end(emit, outcome)

        collect(
          List.delete(watched, entry),
          Map.put(outcomes, entry.index, outcome),
          emit
        )
    end
  end

  defp crashed_outcome(entry, reason) do
    result =
      Tool.text(
        "Tool execution crashed: " <> Exception.format_exit(reason),
        is_error: true
      )

    %Outcome{
      call: entry.call,
      result: result,
      is_error: true,
      duration_ms: nil
    }
  end

  defp prepare(config, assistant, context, signal, call) do
    cond do
      not is_nil(call.arguments_error) ->
        error(call, "Invalid tool call arguments: " <> call.arguments_error)

      true ->
        case Enum.find(context.tools, &(&1.name == call.name)) do
          nil ->
            error(call, "Tool #{inspect(call.name)} not found")

          tool ->
            case JsonSchema.validate_arguments(tool, call.arguments) do
              {:error, message} ->
                error(call, message)

              :ok ->
                prepare_with_hook(
                  config,
                  assistant,
                  context,
                  signal,
                  call,
                  tool
                )
            end
        end
    end
  end

  defp prepare_with_hook(config, assistant, context, signal, call, tool) do
    case config.before_tool_call do
      nil ->
        ready(call, tool)

      hook ->
        hook_result =
          hook.(
            %BeforeToolCallContext{
              assistant: assistant,
              call: call,
              args: call.arguments,
              context: context
            },
            signal
          )

        if Signal.aborted?(signal) do
          error(call, "Operation aborted")
        else
          case hook_result do
            %{block: true} = blocked ->
              %Prepared{
                call: call,
                tool: tool,
                error:
                  case blocked.block_reason do
                    nil -> "Tool execution was blocked"
                    reason -> reason
                  end,
                blocked: true,
                terminate: blocked.block_terminate
              }

            _ ->
              ready(call, tool)
          end
        end
    end
  end

  defp ready(call, tool) do
    %Prepared{
      call: call,
      tool: tool,
      error: nil,
      blocked: false,
      terminate: false
    }
  end

  defp error(call, message) do
    %Prepared{
      call: call,
      tool: nil,
      error: message,
      blocked: false,
      terminate: false
    }
  end

  defp run(config, assistant, context, signal, emit, %Prepared{} = prepared) do
    call = prepared.call

    cond do
      not is_nil(prepared.error) or prepared.blocked ->
        result =
          Tool.text(blocked_reason(prepared),
            is_error: true,
            terminate: prepared.terminate
          )

        outcome(call, result, nil)

      Signal.aborted?(signal) ->
        outcome(call, Tool.text("Operation aborted", is_error: true), nil)

      is_nil(prepared.tool) ->
        outcome(call, Tool.text(blocked_reason(prepared), is_error: true), nil)

      true ->
        tool = prepared.tool

        on_update = fn result ->
          emit.(
            {:tool_execution_update, call.call_id, call.name, call.arguments,
             result}
          )
        end

        started = System.monotonic_time(:millisecond)

        executed =
          try do
            tool.execute.(%Tool.Context{
              tool_call_id: call.call_id,
              args: call.arguments,
              signal: signal,
              on_update: on_update
            })
          rescue
            error -> Tool.text(Exception.message(error), is_error: true)
          end

        duration_ms = System.monotonic_time(:millisecond) - started

        executed =
          apply_after_tool_call(
            config,
            assistant,
            context,
            signal,
            call,
            executed,
            executed.is_error
          )

        outcome(call, executed, duration_ms)
    end
  end

  defp apply_after_tool_call(
         config,
         assistant,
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
        update =
          hook.(
            %AfterToolCallContext{
              assistant: assistant,
              call: call,
              args: call.arguments,
              result: result,
              is_error: is_error,
              context: context
            },
            signal
          )

        case update do
          nil ->
            result

          %ToolResultUpdate{} = update ->
            parts =
              case update.content do
                nil -> result.parts
                parts -> parts
              end

            structured_content =
              case {update.structured_content, update.content} do
                {value, _} when not is_nil(value) -> value
                {nil, parts} when not is_nil(parts) -> nil
                {nil, nil} -> result.structured_content
              end

            %Tool.Result{
              parts: parts,
              details:
                case update.details do
                  nil -> result.details
                  details -> details
                end,
              structured_content: structured_content,
              is_error:
                case update.is_error do
                  nil -> result.is_error
                  value -> value
                end,
              terminate:
                case update.terminate do
                  nil -> result.terminate
                  value -> value
                end
            }
        end
    end
  end

  defp blocked_reason(prepared) do
    cond do
      not is_nil(prepared.error) -> prepared.error
      prepared.blocked -> "Tool execution was blocked"
      true -> "Tool execution failed"
    end
  end

  defp outcome(call, result, duration_ms) do
    %Outcome{
      call: call,
      result: result,
      is_error: result.is_error,
      duration_ms: duration_ms
    }
  end

  defp emit_end(emit, %Outcome{} = outcome) do
    emit.(
      {:tool_execution_end, outcome.call.call_id, outcome.call.name,
       outcome.result, outcome.is_error, outcome.duration_ms}
    )
  end
end
