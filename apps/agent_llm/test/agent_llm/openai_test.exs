defmodule AgentLlm.OpenAITest do
  use ExUnit.Case, async: true

  alias AgentCore.{LlmContext, Message, Model, Signal, StreamOptions}
  alias AgentLlm.OpenAI
  alias AgentLlm.OpenAI.Stream

  @model %Model{
    Model.default()
    | model_id: "test-model",
      model_name: "Test Model",
      provider: "test",
      api: "test"
  }

  test "openai sse parsing" do
    sse =
      [
        ~s(data: {"choices":[{"delta":{"role":"assistant"}}]}),
        "",
        ~s(data: {"choices":[{"delta":{"content":"Hel"}}]}),
        "",
        ~s(data: {"choices":[{"delta":{"content":"lo"}}]}),
        "",
        ~s(data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_1","type":"function","function":{"name":"echo","arguments":"{\\"text\\":"}}]}}]}),
        "",
        ~s(data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"\\"hi\\"}"}}]}}]}),
        "",
        ~s(data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}]}),
        "",
        ~s(data: {"choices":[],"usage":{"prompt_tokens":10,"completion_tokens":5,"total_tokens":15}}),
        "",
        "data: [DONE]",
        ""
      ]
      |> Enum.join("\n")

    {left, right} = String.split_at(sse, div(String.length(sse), 2))

    test_pid = self()
    emit = fn event -> send(test_pid, {:sse_event, event}) end

    stream = Stream.new(@model)
    stream = Stream.chunk(stream, left, emit)
    stream = Stream.chunk(stream, right, emit)
    final = Stream.finish(stream, Signal.create(), emit)

    deltas =
      for {:text_delta, _index, delta, _partial} <- collect_events(),
          into: "",
          do: delta

    assert "Hello" == deltas
    assert "Hello" == Message.text(final)
    assert :tool_use == final.stop_reason
    assert 10 == final.usage.input_tokens
    assert 5 == final.usage.output_tokens
    assert 15 == final.usage.total_tokens

    [call] = Message.tool_calls(final.content)

    assert "echo" == call.name
    assert "{\"text\":\"hi\"}" == Jason.encode!(call.arguments)
  end

  test "provider streams a response over http" do
    {:ok, listen} =
      :gen_tcp.listen(0, [:binary, packet: :raw, active: false, reuseaddr: true])

    {:ok, port} = :inet.port(listen)

    sse =
      [
        ~s(data: {"choices":[{"delta":{"content":"Hel"}}]}),
        "",
        ~s(data: {"choices":[{"delta":{"content":"lo"}}]}),
        "",
        ~s(data: {"choices":[{"delta":{},"finish_reason":"stop"}]}),
        "",
        ~s(data: {"choices":[],"usage":{"prompt_tokens":3,"completion_tokens":2,"total_tokens":5}}),
        "",
        "data: [DONE]",
        ""
      ]
      |> Enum.join("\n")

    _server =
      Task.start(fn ->
        case :gen_tcp.accept(listen, 5000) do
          {:ok, socket} ->
            :gen_tcp.send(
              socket,
              "HTTP/1.1 200 OK\r\ncontent-type: text/event-stream\r\ncontent-length: " <>
                Integer.to_string(byte_size(sse)) <> "\r\n\r\n" <> sse
            )

            :gen_tcp.close(socket)

          {:error, _reason} ->
            :ok
        end
      end)

    model = %Model{
      @model
      | base_url: "http://localhost:#{Integer.to_string(port)}/v1"
    }

    stream_fn = OpenAI.create(api_key: "test-key")

    context = %LlmContext{messages: [Message.user("hi")], tools: []}
    options = %StreamOptions{api_key: "test-key", signal: Signal.create()}

    test_pid = self()
    emit = fn event -> send(test_pid, {:sse_event, event}) end

    final = stream_fn.(model, context, options, emit)

    assert "Hello" == Message.text(final)
    assert :stop == final.stop_reason
    assert 5 == final.usage.total_tokens

    deltas =
      for {:text_delta, _index, delta, _partial} <- collect_events(),
          into: "",
          do: delta

    assert "Hello" == deltas

    :gen_tcp.close(listen)
  end

  defp collect_events do
    receive do
      {:sse_event, event} -> [event | collect_events()]
    after
      0 -> []
    end
  end
end
