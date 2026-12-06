defmodule AgentLlm.OpenAITest do
  use ExUnit.Case, async: true

  alias AgentCore.{Ref, Signal, Types}
  alias AgentCore.Types.Model
  alias AgentLlm.OpenAI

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

    events = Ref.new([])

    emit = fn event -> Ref.update(events, &[event | &1]) end

    final =
      OpenAI.stream_response(
        @model,
        String.split(sse, "\n"),
        Signal.create(),
        emit
      )

    deltas =
      events
      |> Ref.get()
      |> Enum.reverse()
      |> Enum.filter(&match?({:text_delta, _index, _delta, _partial}, &1))
      |> Enum.map(fn {:text_delta, _index, delta, _partial} -> delta end)
      |> Enum.join("")

    assert "Hello" == deltas
    assert "Hello" == Types.assistant_text_of_content(final.content)
    assert :tool_use == final.stop_reason
    assert 10 == final.usage.input_tokens
    assert 5 == final.usage.output_tokens
    assert 15 == final.usage.total_tokens

    [call] = Types.assistant_tool_calls(final.content)

    assert "echo" == call.name
    assert "{\"text\":\"hi\"}" == Jason.encode!(call.arguments)
  end
end
