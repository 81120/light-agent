defmodule AgentCoreTest do
  use ExUnit.Case, async: false

  alias AgentCore.{Agent, BuiltinTools, Ref, Schema, Types}

  alias AgentCore.Types.{
    AssistantMessage,
    CustomMessage,
    ToolResultMessage,
    UserMessage
  }

  alias AgentCoreTest.Scripted

  defp model do
    %Types.Model{
      model_id: "test-model",
      model_name: "Test Model",
      provider: "test",
      api: "test",
      base_url: "",
      context_window: 0,
      max_tokens: 0
    }
  end

  defp collect_events(agent, fun) do
    events = Ref.new([])

    unsubscribe =
      Agent.subscribe(agent, fn event -> Ref.update(events, &[event | &1]) end)

    fun.()
    unsubscribe.()
    Enum.reverse(Ref.get(events))
  end

  defp last_assistant(agent) do
    agent
    |> Agent.get_messages()
    |> Enum.reverse()
    |> Enum.find(&match?(%AssistantMessage{}, &1))
  end

  defp tool_results(agent) do
    Enum.filter(Agent.get_messages(agent), &match?(%ToolResultMessage{}, &1))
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
    Types.make_tool(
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

        Types.tool_text(text)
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
      Agent.create(
        system_prompt: "You are helpful.",
        model: model(),
        stream_fn: Scripted.create([{:say, "Hello, world!"}])
      )

    events = collect_events(agent, fn -> Agent.prompt(agent, "Hi") end)

    assert has_event("agent_start", events)
    assert has_event("agent_end", events)
    assert has_event("turn_start", events)
    assert has_event("turn_end", events)
    assert has_event("message_update", events)
    assert length(Agent.get_messages(agent)) == 3

    assistant = last_assistant(agent)
    assert Types.assistant_text_of_content(assistant.content) == "Hello, world!"
    assert assistant.stop_reason == :stop
    refute Agent.get_is_streaming(agent)
  end

  test "tool call flow" do
    agent =
      Agent.create(
        model: model(),
        tools: [echo_tool()],
        stream_fn:
          Scripted.create([
            {:call_tools, [{"echo", %{"text" => "hi"}}]},
            {:say, "Tool said hi"}
          ])
      )

    events = collect_events(agent, fn -> Agent.prompt(agent, "Echo hi") end)

    assert has_event("tool_execution_start", events)
    assert has_event("tool_execution_end", events)
    assert length(Agent.get_messages(agent)) == 4

    result = hd(tool_results(agent))
    refute result.is_error
    assert Types.message_text(result) == "hi"
    assert last_assistant(agent).stop_reason == :stop
  end

  test "unknown tool" do
    agent =
      Agent.create(
        model: model(),
        stream_fn:
          Scripted.create([
            {:call_tools, [{"does_not_exist", %{}}]},
            {:say, "recovered"}
          ])
      )

    Agent.prompt(agent, "Use a tool")

    result = hd(tool_results(agent))
    assert result.is_error
    assert String.contains?(Types.message_text(result), "not found")
  end

  test "schema validation" do
    agent =
      Agent.create(
        model: model(),
        tools: [echo_tool()],
        stream_fn:
          Scripted.create([
            {:call_tools, [{"echo", %{}}]},
            {:say, "fixed"}
          ])
      )

    Agent.prompt(agent, "Echo nothing")

    result = hd(tool_results(agent))
    assert result.is_error

    assert String.contains?(
             Types.message_text(result),
             "missing required property"
           )
  end

  test "before hook block" do
    executed = Ref.new(false)

    dangerous =
      Types.make_tool(
        "dangerous",
        "Must not run",
        Schema.obj([]),
        fn _context ->
          Ref.put(executed, true)
          Types.tool_text("ran")
        end
      )

    before_tool_call = fn _context, _signal ->
      %Types.BeforeToolCallResult{
        block: true,
        block_reason: "blocked by policy",
        block_terminate: false
      }
    end

    agent =
      Agent.create(
        model: model(),
        tools: [dangerous],
        before_tool_call: before_tool_call,
        stream_fn:
          Scripted.create([
            {:call_tools, [{"dangerous", %{}}]},
            {:say, "ok"}
          ])
      )

    Agent.prompt(agent, "Do not run it")

    refute Ref.get(executed)

    result = hd(tool_results(agent))
    assert result.is_error
    assert Types.message_text(result) == "blocked by policy"
  end

  test "parallel tools" do
    parent = self()
    seq = :atomics.new(1, [])
    starts = :atomics.new(1, [])

    parallel_tool =
      Types.make_tool(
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
          Types.tool_text("done")
        end
      )

    agent =
      Agent.create(
        model: model(),
        tools: [parallel_tool],
        stream_fn:
          Scripted.create([
            {:call_tools, [{"concurrent", %{}}, {"concurrent", %{}}]},
            {:say, "both done"}
          ])
      )

    Agent.prompt(agent, "Run twice")

    log = flush_log() |> Enum.sort() |> Enum.map(fn {_n, entry} -> entry end)
    assert log == ["start", "start", "end", "end"]
  end

  test "sequential override" do
    parent = self()
    seq = :atomics.new(1, [])

    sequential_tool =
      Types.make_tool(
        "serial",
        "Forces sequential execution",
        Schema.obj([]),
        fn _context ->
          n = :atomics.add_get(seq, 1, 1)
          send(parent, {n, "start"})
          n = :atomics.add_get(seq, 1, 1)
          send(parent, {n, "end"})
          Types.tool_text("done")
        end,
        execution_mode: :sequential
      )

    agent =
      Agent.create(
        model: model(),
        tools: [sequential_tool],
        stream_fn:
          Scripted.create([
            {:call_tools, [{"serial", %{}}, {"serial", %{}}]},
            {:say, "done"}
          ])
      )

    Agent.prompt(agent, "Run twice")

    log = flush_log() |> Enum.sort() |> Enum.map(fn {_n, entry} -> entry end)
    assert log == ["start", "end", "start", "end"]
  end

  test "steering" do
    agent_ref = Ref.new(nil)

    before_tool_call = fn _context, _signal ->
      case Ref.get(agent_ref) do
        nil ->
          nil

        agent ->
          Agent.steer(agent, Types.user("steer from hook"))
          nil
      end
    end

    agent =
      Agent.create(
        model: model(),
        tools: [echo_tool()],
        before_tool_call: before_tool_call,
        steering_mode: :one_at_a_time,
        stream_fn:
          Scripted.create([
            {:call_tools, [{"echo", %{"text" => "x"}}]},
            {:say, "after steering"}
          ])
      )

    Ref.put(agent_ref, agent)
    Agent.prompt(agent, "start")

    roles_and_text =
      Enum.flat_map(Agent.get_messages(agent), fn
        %UserMessage{} = message ->
          ["user:" <> Types.message_text(message)]

        %AssistantMessage{} = message ->
          ["assistant:" <> Types.assistant_text_of_content(message.content)]

        _other ->
          []
      end)

    assert "user:steer from hook" in roles_and_text
  end

  test "finish turn end" do
    agent =
      Agent.create(
        model: model(),
        tools: [echo_tool()],
        finish_turn: fn _turn, _signal -> :end end,
        stream_fn:
          Scripted.create([
            {:call_tools, [{"echo", %{"text" => "x"}}]},
            {:say, "should not run"}
          ])
      )

    Agent.prompt(agent, "start")

    assistant_texts =
      for %AssistantMessage{} = message <- Agent.get_messages(agent) do
        Types.assistant_text_of_content(message.content)
      end

    refute "should not run" in assistant_texts
  end

  test "error and abort" do
    agent =
      Agent.create(
        model: model(),
        stream_fn: Scripted.create([{:fail, "provider exploded"}])
      )

    Agent.prompt(agent, "fail")

    assistant = last_assistant(agent)
    assert assistant.stop_reason == :error
    assert Agent.get_error_message(agent) != nil

    aborted =
      Agent.create(model: model(), stream_fn: Scripted.create([:cancel]))

    Agent.prompt(aborted, "cancel")
    assert last_assistant(aborted).stop_reason == :aborted
  end

  test "continue with queue" do
    agent =
      Agent.create(
        model: model(),
        messages: [Types.assistant_text("partial")],
        stream_fn: Scripted.create([{:say, "continued"}])
      )

    Agent.steer(agent, Types.user("please continue"))
    Agent.continue_(agent)

    assert Types.assistant_text_of_content(last_assistant(agent).content) ==
             "continued"
  end

  test "transform and convert" do
    seen = Ref.new([])
    base = Scripted.create([{:say, "ok"}])

    stream_fn = fn model, context, options, emit ->
      Ref.put(seen, context.messages)
      base.(model, context, options, emit)
    end

    convert_to_llm = fn messages ->
      Enum.reject(messages, &match?(%CustomMessage{}, &1))
    end

    agent =
      Agent.create(
        model: model(),
        stream_fn: stream_fn,
        convert_to_llm: convert_to_llm,
        messages: [
          Types.custom("notification", "hello", 0.0),
          Types.user_parts([{:text, %{text: "hi"}}], 0.0)
        ]
      )

    Agent.prompt(agent, "there")

    roles = Enum.map(Ref.get(seen), &Types.message_role/1)
    refute "notification" in roles
  end

  test "builtin tools set" do
    names = Enum.map(BuiltinTools.create(), & &1.name)
    assert names == ["read_file", "write_file", "bash"]
  end
end
