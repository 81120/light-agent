defmodule Baymax.TranscriptTest do
  use ExUnit.Case, async: true

  alias AgentCore.Message
  alias AgentTui.{Box, Component, ScrollView, Tui, Utils, VirtualTerminal}
  alias Baymax.Transcript

  defp make_tui do
    {:ok, vt} = VirtualTerminal.start_link(80, 24)
    {:ok, tui} = Tui.start_link(vt)
    tui
  end

  defp message, do: Message.assistant_text("", timestamp: 0.0)

  defp plain(children, index) do
    children
    |> Enum.at(index)
    |> Component.render(60)
    |> Enum.map(&Utils.strip_terminal_sequences/1)
  end

  test "thought row has margin to block" do
    tui = make_tui()
    scroll = ScrollView.new(tui)
    t = Transcript.new(tui, scroll)
    msg = message()

    t =
      t
      |> Transcript.handle_event(
        {:message_update, msg, {:thinking_start, 0, false}}
      )
      |> Transcript.handle_event(
        {:message_update, msg, {:thinking_delta, 0, "hmm", false}}
      )
      |> Transcript.handle_event(
        {:message_update, msg, {:thinking_end, 0, "hmm", false}}
      )
      |> Transcript.handle_event(
        {:message_update, msg, {:text_delta, 0, "hello", false}}
      )

    children = t |> Transcript.container() |> Box.children()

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
    scroll = ScrollView.new(tui)
    t = Transcript.new(tui, scroll)

    t = Transcript.add_aborted(t)

    children = t |> Transcript.container() |> Box.children()

    assert length(children) == 3

    lines = plain(children, 2)

    assert Enum.any?(lines, &String.starts_with?(&1, "▌"))
    assert Enum.any?(lines, &String.contains?(&1, "aborted"))
  end
end
