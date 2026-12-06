defmodule AgentTui.MessagePanelTest do
  use ExUnit.Case, async: true

  alias AgentTui.{Markdown, MessagePanel, Text, Theme, Utils}

  defp layout_text(s), do: Text.new(text_value: s, padding_x: 0, padding_y: 0)

  test "render" do
    panel =
      MessagePanel.new(
        child: layout_text("hello"),
        rail_color: Theme.blue_color(),
        padding_x: 1
      )

    raw = MessagePanel.render(panel, 20)
    plain = Enum.map(raw, &Utils.strip_terminal_sequences/1)
    assert length(raw) == 4

    assert Enum.all?(plain, fn line ->
             not (String.starts_with?(line, "╭") or
                    String.starts_with?(line, "╰") or
                    String.ends_with?(line, "│"))
           end)

    assert String.starts_with?(Enum.at(plain, 0), "▌")
    assert String.starts_with?(Enum.at(plain, 1), "▌")
    assert String.contains?(Enum.at(plain, 1), "hello")

    assert Enum.all?(plain, fn line -> Utils.visible_width(line) == 20 end)

    assert Enum.any?(raw, fn line ->
             String.contains?(line, Theme.bg_code(Theme.panel_bg_color()))
           end)
  end

  test "gap style" do
    panel =
      MessagePanel.new(
        child: layout_text("hi"),
        gap_style: Theme.panel_alt_style()
      )

    raw = MessagePanel.render(panel, 20)
    assert length(raw) == 4

    assert String.contains?(
             Enum.at(raw, 3),
             Theme.bg_code(Theme.panel_alt_bg_color())
           )

    refute String.contains?(
             Enum.at(raw, 3),
             Theme.bg_code(Theme.default_bg_color())
           )
  end

  test "markdown table" do
    md = Markdown.new()
    Markdown.set_text(md, "| A | B |\n| --- | --- |\n| x | y |")
    panel = MessagePanel.new(child: md)

    plain =
      MessagePanel.render(panel, 40)
      |> Enum.map(&Utils.strip_terminal_sequences/1)

    assert Enum.any?(plain, &String.contains?(&1, "┌"))
    assert Enum.any?(plain, &String.contains?(&1, "A"))

    assert Enum.all?(plain, fn line -> Utils.visible_width(line) == 40 end)
  end
end
