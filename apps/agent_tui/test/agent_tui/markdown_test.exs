defmodule AgentTui.MarkdownTest do
  use ExUnit.Case, async: true

  alias AgentTui.{Component, Markdown, Theme, Tui, Utils, VirtualTerminal}

  defp md_lines(text, width), do: Markdown.render_markdown(width, text)

  defp md_plain(text, width),
    do: Enum.map(md_lines(text, width), &Utils.strip_terminal_sequences/1)

  test "headings" do
    plain = md_plain("# Title", 40)
    assert Enum.at(plain, 0) == "Title"
    styled = Enum.at(md_lines("# Title", 40), 0)
    assert String.contains?(styled, "\e[1;97m")
  end

  test "code block" do
    plain = md_plain("```\nlet x = 1\n```", 20)
    assert length(plain) == 1
    assert String.contains?(Enum.at(plain, 0), "let x = 1")
    styled = Enum.at(md_lines("```\nlet x = 1\n```", 20), 0)
    assert String.contains?(styled, "\e[48;5;236m")
  end

  test "inline" do
    styled = Enum.at(md_lines("use `foo` here", 40), 0)
    assert String.contains?(styled, "\e[90mfoo\e[0m")
    bold = Enum.at(md_lines("**bold**", 40), 0)
    assert String.contains?(bold, "\e[1mbold\e[0m")
    link = Enum.at(md_plain("[text](http://x)", 40), 0)
    assert link == "text"
  end

  test "lists" do
    plain = md_plain("- a\n- b", 20)
    assert Enum.at(plain, 0) == "• a"
    assert Enum.at(plain, 1) == "• b"
    ordered = md_plain("1. first", 20)
    assert Enum.at(ordered, 0) == "1. first"
  end

  test "blocks" do
    plain = md_plain("a\n\nb", 20)
    assert length(plain) == 3
    quote = Enum.at(md_plain("> quoted", 20), 0)
    assert quote == "│ quoted"
  end

  test "wrap" do
    long = String.duplicate("a", 100)
    lines = md_plain(long, 20)
    assert length(lines) == 5
    Enum.each(lines, fn line -> assert Utils.visible_width(line) <= 20 end)
  end

  test "component" do
    {:ok, vt} = VirtualTerminal.start_link(80, 24)
    {:ok, tui} = Tui.start_link(vt)
    m = Markdown.new(tui)
    Markdown.set_text(m, "# Hi")
    first = Component.render(m, 20)
    second = Component.render(m, 20)
    assert second == first
    assert Component.state(m).cached_lines == first
    assert Component.state(m).cached_width == 20
    Markdown.set_text(m, "# Bye")
    third = Component.render(m, 20)
    refute third == first
    assert Component.state(m).cached_lines == third
  end

  test "table row" do
    assert Markdown.split_table_row("| a | b |") == ["a", "b"]
    assert Markdown.split_table_row("| `a|b` | c |") == ["`a|b`", "c"]
    assert Markdown.split_table_row("| a \\| b | c |") == ["a | b", "c"]
    assert Markdown.is_table_delimiter_row("| :--- | ---: | :---: |")
    refute Markdown.is_table_delimiter_row("| text | --- |")
  end

  test "table" do
    text =
      Enum.join(
        [
          "| Name | Value |",
          "| :--- | ---: |",
          "| a | `b|c` |",
          "| longer | 2 |"
        ],
        "\n"
      )

    plain = md_plain(text, 40)
    assert length(plain) == 7
    assert Enum.at(plain, 0) == "┌────────┬───────┐"
    assert Enum.at(plain, 1) == "│ Name   │ Value │"
    assert Enum.at(plain, 2) == "├────────┼───────┤"
    assert String.contains?(Enum.at(plain, 3), "b|c")
    assert String.contains?(Enum.at(plain, 5), "    2 │")
    assert Enum.at(plain, 6) == "└────────┴───────┘"
    styled = md_lines(text, 40)

    assert String.contains?(
             Enum.at(styled, 0),
             Theme.fg_code(Theme.blue_color())
           )

    Enum.each(plain, fn line -> assert Utils.visible_width(line) <= 40 end)
  end

  test "table narrow" do
    text = Enum.join(["| A | B |", "| --- | --- |", "| x | y |"], "\n")
    plain = md_plain(text, 6)
    assert Enum.any?(plain, &String.contains?(&1, " | "))
    Enum.each(plain, fn line -> assert Utils.visible_width(line) <= 6 end)
  end
end
