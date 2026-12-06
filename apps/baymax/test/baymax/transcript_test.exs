defmodule Baymax.TranscriptTest do
  use ExUnit.Case, async: true

  alias AgentCore.Types
  alias AgentCore.Types.AssistantMessage
  alias AgentTui.{Component, ScrollView, Tui, Utils, VirtualTerminal}
  alias Baymax.Transcript

  defp make_tui do
    Tui.new(VirtualTerminal.new(80, 24))
  end

  defp message do
    %AssistantMessage{
      content: [],
      api: "unknown",
      provider: "unknown",
      model: "unknown",
      usage: %Types.Usage{
        input_tokens: 0,
        output_tokens: 0,
        cache_read_tokens: 0,
        cache_write_tokens: 0,
        reasoning_tokens: nil,
        total_tokens: 0,
        cost_usd: 0.0
      },
      stop_reason: :stop,
      error_message: nil,
      timestamp: 0.0
    }
  end

  defp plain(children, index) do
    children
    |> Enum.at(index)
    |> Component.render(60)
    |> Enum.map(&Utils.strip_terminal_sequences/1)
  end

  test "thought row has margin to block" do
    tui = make_tui()
    scroll = ScrollView.new()
    t = Transcript.new(tui, scroll)
    msg = message()

    fire = fn event -> Transcript.handle_event(t, event) end

    fire.({:message_update, msg, {:thinking_start, 0, false}})
    fire.({:message_update, msg, {:thinking_delta, 0, "hmm", false}})
    fire.({:message_update, msg, {:thinking_end, 0, "hmm", false}})
    fire.({:message_update, msg, {:text_delta, 0, "hello", false}})

    children = t |> Transcript.container() |> Component.children()

    assert length(children) == 6

    thought = plain(children, 2)
    body = plain(children, 3)
    margin = plain(children, 4)
    block = plain(children, 5)

    assert Enum.any?(thought, &String.contains?(&1, "Thought"))
    assert Enum.any?(body, &String.contains?(&1, "hmm"))
    assert Enum.all?(margin, &(&1 == ""))
    assert Enum.any?(block, &String.starts_with?(&1, "▌"))
    assert Enum.any?(block, &String.contains?(&1, "hello"))
  end

  test "add aborted panel" do
    tui = make_tui()
    scroll = ScrollView.new()
    t = Transcript.new(tui, scroll)

    Transcript.add_aborted(t)

    children = t |> Transcript.container() |> Component.children()

    assert length(children) == 3

    lines = plain(children, 2)

    assert Enum.any?(lines, &String.starts_with?(&1, "▌"))
    assert Enum.any?(lines, &String.contains?(&1, "aborted"))
  end
end
