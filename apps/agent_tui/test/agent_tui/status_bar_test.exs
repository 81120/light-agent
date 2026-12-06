defmodule AgentTui.StatusBarTest do
  use ExUnit.Case, async: true

  alias AgentTui.{StatusBar, Utils}

  test "render" do
    data = %StatusBar.StatusData{
      st_working: true,
      st_tokens: 12_345,
      st_context_window: 128_000,
      st_cost_usd: 0.12,
      st_hints: "ctrl+p commands"
    }

    bar = StatusBar.new(fn -> data end)
    line = Enum.at(StatusBar.render(bar, 60), 0)
    plain = Utils.strip_terminal_sequences(line)
    assert Utils.visible_width(line) == 60
    assert String.starts_with?(plain, "● Working")
    assert String.contains?(plain, "12.3K (9%)")
    assert String.contains?(plain, "$0.12")
    assert String.contains?(plain, "ctrl+p commands")
    idle_bar = StatusBar.new(fn -> %{data | st_working: false} end)

    idle =
      Utils.strip_terminal_sequences(Enum.at(StatusBar.render(idle_bar, 60), 0))

    assert String.starts_with?(idle, "● Ready")
    narrow_bar = StatusBar.new(fn -> data end)
    narrow = StatusBar.render(narrow_bar, 20)
    assert Utils.visible_width(Enum.at(narrow, 0)) == 20
    padded_bar = StatusBar.new(fn -> data end, padding_x: 2)
    padded = StatusBar.render(padded_bar, 64)
    padded_plain = Utils.strip_terminal_sequences(Enum.at(padded, 0))
    assert Utils.visible_width(Enum.at(padded, 0)) == 64
    assert String.starts_with?(padded_plain, "  ● Working")
  end
end
