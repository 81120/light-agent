defmodule AgentTui.BorderedTest do
  use ExUnit.Case, async: true

  alias AgentTui.{Bordered, Text}

  defp layout_text(s), do: Text.new(text_value: s, padding_x: 0, padding_y: 0)

  test "basic" do
    b = Bordered.new()
    assert length(Bordered.render(b, 6)) == 2
    Bordered.set_child(b, layout_text("hi"))
    lines = Bordered.render(b, 10)
    assert length(lines) == 3
    assert Enum.at(lines, 0) == "╭────────╮"
    assert Enum.at(lines, 1) == "│ hi     │"
    assert Enum.at(lines, 2) == "╰────────╯"
  end

  test "title" do
    b = Bordered.new(title: "T")
    Bordered.set_child(b, layout_text("x"))
    assert Enum.at(Bordered.render(b, 10), 0) == "╭─ T ────╮"
    Bordered.set_title(b, nil)
    assert Enum.at(Bordered.render(b, 10), 0) == "╭────────╮"
  end

  test "padding" do
    b = Bordered.new(padding_y: 1)
    Bordered.set_child(b, layout_text("x"))
    lines = Bordered.render(b, 8)
    assert length(lines) == 5
    assert Enum.at(lines, 1) == "│      │"
    assert Enum.at(lines, 3) == "│      │"
  end

  test "border color" do
    b = Bordered.new(border_color: fn s -> "\e[31m" <> s <> "\e[0m" end)
    lines = Bordered.render(b, 6)
    assert String.starts_with?(Enum.at(lines, 0), "\e[31m╭")
    assert String.starts_with?(Enum.at(lines, 1), "\e[31m╰")
  end
end

defmodule AgentTui.ThemeTest do
  use ExUnit.Case, async: true

  alias AgentTui.{Theme, Utils}

  test "paint line" do
    painted = Theme.paint_line(Theme.default_style(), 6, Theme.accent("hi"))
    assert Utils.visible_width(painted) == 6
    assert Utils.strip_terminal_sequences(painted) == "hi    "

    assert String.contains?(painted, Theme.bg_code(Theme.default_bg_color()))

    assert String.contains?(painted, "\e[39m" <> Theme.default_style())
    long = Theme.paint_line(Theme.default_style(), 2, "hello")
    assert Utils.visible_width(long) == 5
  end
end
