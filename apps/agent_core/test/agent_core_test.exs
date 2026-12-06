defmodule AgentCoreTest do
  use ExUnit.Case, async: false

  alias AgentCore.{Agent, BuiltinTools, Message, Model, Schema, Tool}
  alias AgentCore.Message.{AssistantMessage, ToolResultMessage, UserMessage}

  alias AgentCoreTest.Scripted

  defp model do
    %Model{
      model_id: "test-model",
      model_name: "Test Model",
      provider: "test",
      api: "test",
      base_url: "",
      context_window: 0,
      max_tokens: 0
    }
  end

  defp scripted!(steps) do
    {:ok, stream_fn} = Scripted.start_link(steps)
    stream_fn
  end

  defp start_agent!(opts) do
    {:ok, agent} = Agent.start_link(opts)
    agent
  end

  defp collect_events(agent, fun) do
    _unsubscribe = Agent.subscribe(agent, self())
    fun.()
    drain_events()
  end

  defp drain_events do
    receive do
      {:agent_event, event} -> [event | drain_events()]
    after
      0 -> []
    end
  end

  defp last_assistant(agent) do
    agent
    |> Agent.messages()
    |> Enum.reverse()
    |> Enum.find(&match?(%AssistantMessage{}, &1))
  end

  defp tool_results(agent) do
    Enum.filter(Agent.messages(agent), &match?(%ToolResultMessage{}, &1))
  end

  defp event_names(events) do
    Enum.map(events, fn
      :agent_start ->
        "agent_start"

      {:agent_end, _new_messages} ->
        "agent_end"

      :turn_start ->
        "turn_start"

      {:turn_end, _message, _tool_results} ->
        "turn_end"

      {:message_start, _message} ->
        "message_start"

      {:message_update, _message, _event} ->
        "message_update"

      {:message_end, _message} ->
        "message_end"

      {:tool_execution_start, _id, _name, _args} ->
        "tool_execution_start"

      {:tool_execution_update, _id, _name, _args, _partial} ->
        "tool_execution_update"

      {:tool_execution_end, _id, _name, _result, _is_error, _duration} ->
        "tool_execution_end"
    end)
  end

  defp has_event(name, events), do: name in event_names(events)

  defp echo_tool do
    Tool.build(
      "echo",
      "Echo the provided text back",
      Schema.obj([{"text", Schema.str(description: "Text to echo")}],
        required: ["text"]
      ),
      fn context ->
        text =
          case Map.get(context.args, "text") do
            t when is_binary(t) -> t
            _ -> "missing"
          end

        Tool.text(text)
      end
    )
  end

  defp flush_log do
    receive do
      {n, entry} when is_integer(n) and is_binary(entry) ->
        [{n, entry} | flush_log()]
    after
      0 -> []
    end
  end

  defp spin_until(counter, target) do
    if :atomics.get(counter, 1) < target do
      Process.sleep(1)
      spin_until(counter, target)
    end
  end

  test "text response" do
    agent =
      start_agent!(
        system_prompt: "You are helpful.",
        model: model(),
        stream_fn: scripted!([{:say, "Hello, world!"}])
      )

    events = collect_events(agent, fn -> Agent.prompt_sync(agent, "Hi") end)

    assert has_event("agent_start", events)
    assert has_event("agent_end", events)
    assert has_event("turn_start", events)
    assert has_event("turn_end", events)
    assert has_event("message_update", events)
    assert length(Agent.messages(agent)) == 3

    assistant = last_assistant(agent)
    assert Message.text(assistant) == "Hello, world!"
    assert assistant.stop_reason == :stop
    refute Agent.streaming?(agent)
  end

  test "tool call flow" do
    agent =
      start_agent!(
        model: model(),
        tools: [echo_tool()],
        stream_fn:
          scripted!([
            {:call_tools, [{"echo", %{"text" => "hi"}}]},
            {:say, "Tool said hi"}
          ])
      )

    events =
      collect_events(agent, fn -> Agent.prompt_sync(agent, "Echo hi") end)

    assert has_event("tool_execution_start", events)
    assert has_event("tool_execution_end", events)
    assert length(Agent.messages(agent)) == 4

    result = hd(tool_results(agent))
    refute result.is_error
    assert Message.text(result) == "hi"
    assert last_assistant(agent).stop_reason == :stop
  end

  test "unknown tool" do
    agent =
      start_agent!(
        model: model(),
        stream_fn:
          scripted!([
            {:call_tools, [{"does_not_exist", %{}}]},
            {:say, "recovered"}
          ])
      )

    Agent.prompt_sync(agent, "Use a tool")

    result = hd(tool_results(agent))
    assert result.is_error
    assert String.contains?(Message.text(result), "not found")
  end

  test "schema validation" do
    agent =
      start_agent!(
        model: model(),
        tools: [echo_tool()],
        stream_fn:
          scripted!([
            {:call_tools, [{"echo", %{}}]},
            {:say, "fixed"}
          ])
      )

    Agent.prompt_sync(agent, "Echo nothing")

    result = hd(tool_results(agent))
    assert result.is_error

    assert String.contains?(
             Message.text(result),
             "missing required property"
           )
  end

  test "before hook block" do
    executed = :atomics.new(1, [])

    dangerous =
      Tool.build(
        "dangerous",
        "Must not run",
        Schema.obj([]),
        fn _context ->
          :atomics.put(executed, 1, 1)
          Tool.text("ran")
        end
      )

    before_tool_call = fn _context, _signal ->
      %AgentCore.Hooks.BeforeToolCallResult{
        block: true,
        block_reason: "blocked by policy",
        block_terminate: false
      }
    end

    agent =
      start_agent!(
        model: model(),
        tools: [dangerous],
        before_tool_call: before_tool_call,
        stream_fn:
          scripted!([
            {:call_tools, [{"dangerous", %{}}]},
            {:say, "ok"}
          ])
      )

    Agent.prompt_sync(agent, "Do not run it")

    refute :atomics.get(executed, 1) == 1

    result = hd(tool_results(agent))
    assert result.is_error
    assert Message.text(result) == "blocked by policy"
  end

  test "parallel tools" do
    parent = self()
    seq = :atomics.new(1, [])
    starts = :atomics.new(1, [])

    parallel_tool =
      Tool.build(
        "concurrent",
        "Test concurrency",
        Schema.obj([]),
        fn _context ->
          n = :atomics.add_get(seq, 1, 1)
          send(parent, {n, "start"})
          :atomics.add_get(starts, 1, 1)
          spin_until(starts, 2)
          n = :atomics.add_get(seq, 1, 1)
          send(parent, {n, "end"})
          Tool.text("done")
        end
      )

    agent =
      start_agent!(
        model: model(),
        tools: [parallel_tool],
        stream_fn:
          scripted!([
            {:call_tools, [{"concurrent", %{}}, {"concurrent", %{}}]},
            {:say, "both done"}
          ])
      )

    Agent.prompt_sync(agent, "Run twice")

    log = flush_log() |> Enum.sort() |> Enum.map(fn {_n, entry} -> entry end)
    assert log == ["start", "start", "end", "end"]
  end

  test "sequential override" do
    parent = self()
    seq = :atomics.new(1, [])

    sequential_tool =
      Tool.build(
        "serial",
        "Forces sequential execution",
        Schema.obj([]),
        fn _context ->
          n = :atomics.add_get(seq, 1, 1)
          send(parent, {n, "start"})
          n = :atomics.add_get(seq, 1, 1)
          send(parent, {n, "end"})
          Tool.text("done")
        end,
        execution_mode: :sequential
      )

    agent =
      start_agent!(
        model: model(),
        tools: [sequential_tool],
        stream_fn:
          scripted!([
            {:call_tools, [{"serial", %{}}, {"serial", %{}}]},
            {:say, "done"}
          ])
      )

    Agent.prompt_sync(agent, "Run twice")

    log = flush_log() |> Enum.sort() |> Enum.map(fn {_n, entry} -> entry end)
    assert log == ["start", "end", "start", "end"]
  end

  test "steering" do
    before_tool_call = fn _context, _signal ->
      Agent.steer(:steering_agent, Message.user("steer from hook"))
      nil
    end

    agent =
      start_agent!(
        name: :steering_agent,
        model: model(),
        tools: [echo_tool()],
        before_tool_call: before_tool_call,
        steering_mode: :one_at_a_time,
        stream_fn:
          scripted!([
            {:call_tools, [{"echo", %{"text" => "x"}}]},
            {:say, "after steering"}
          ])
      )

    Agent.prompt_sync(agent, "start")

    roles_and_text =
      Enum.flat_map(Agent.messages(agent), fn
        %UserMessage{} = message ->
          ["user:" <> Message.text(message)]

        %AssistantMessage{} = message ->
          ["assistant:" <> Message.text(message)]

        _other ->
          []
      end)

    assert "user:steer from hook" in roles_and_text
  end

  test "finish turn end" do
    agent =
      start_agent!(
        model: model(),
        tools: [echo_tool()],
        finish_turn: fn _turn, _signal -> :end end,
        stream_fn:
          scripted!([
            {:call_tools, [{"echo", %{"text" => "x"}}]},
            {:say, "should not run"}
          ])
      )

    Agent.prompt_sync(agent, "start")

    assistant_texts =
      for %AssistantMessage{} = message <- Agent.messages(agent) do
        Message.text(message)
      end

    refute "should not run" in assistant_texts
  end

  test "error and abort" do
    agent =
      start_agent!(
        model: model(),
        stream_fn: scripted!([{:fail, "provider exploded"}])
      )

    Agent.prompt_sync(agent, "fail")

    assistant = last_assistant(agent)
    assert assistant.stop_reason == :error
    assert Agent.error(agent) != nil

    aborted =
      start_agent!(model: model(), stream_fn: scripted!([:cancel]))

    Agent.prompt_sync(aborted, "cancel")
    assert last_assistant(aborted).stop_reason == :aborted
  end

  test "continue with queue" do
    agent =
      start_agent!(
        model: model(),
        messages: [Message.assistant_text("partial")],
        stream_fn: scripted!([{:say, "continued"}])
      )

    Agent.steer(agent, Message.user("please continue"))
    Agent.continue_sync(agent)

    assert Message.text(last_assistant(agent)) == "continued"
  end

  test "transform and convert" do
    parent = self()
    base = scripted!([{:say, "ok"}])

    stream_fn = fn model, context, options, emit ->
      send(parent, {:seen, context.messages})
      base.(model, context, options, emit)
    end

    convert_to_llm = fn messages ->
      Enum.reject(messages, &match?(%Message.CustomMessage{}, &1))
    end

    agent =
      start_agent!(
        model: model(),
        stream_fn: stream_fn,
        convert_to_llm: convert_to_llm,
        messages: [
          Message.custom("notification", "hello", 0.0),
          Message.user_parts([{:text, "hi"}], 0.0)
        ]
      )

    Agent.prompt_sync(agent, "there")

    assert_received {:seen, seen}
    roles = Enum.map(seen, &Message.role/1)
    refute "notification" in roles
  end

  test "builtin tools set" do
    names = Enum.map(BuiltinTools.create(), & &1.name)
    assert names == ["read_file", "write_file", "bash"]
  end
end
