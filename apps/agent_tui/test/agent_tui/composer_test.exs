defmodule AgentTui.ComposerTest do
  use ExUnit.Case, async: true

  alias AgentTui.{Component, Composer, Text, Theme, Tui, Utils, VirtualTerminal}

  defp make_tui do
    {:ok, vt} = VirtualTerminal.start_link(80, 24)
    {:ok, tui} = Tui.start_link(vt)
    tui
  end

  defp layout_text(tui, s),
    do: Text.new(tui, text_value: s, padding_x: 0, padding_y: 0)

  test "empty" do
    tui = make_tui()
    composer = Composer.new(tui)
    raw = Component.render(composer, 20)
    lines = Enum.map(raw, &Utils.strip_terminal_sequences/1)
    assert length(lines) == 2
    assert String.starts_with?(Enum.at(lines, 0), " ❯")

    assert Enum.all?(lines, fn line ->
             not (String.contains?(line, "╭") or String.contains?(line, "╰") or
                    String.contains?(line, "│"))
           end)

    assert String.contains?(
             Enum.at(raw, 1),
             Theme.bg_code(Theme.panel_bg_color())
           )

    assert Enum.all?(lines, fn line -> Utils.visible_width(line) == 20 end)
    inset = Composer.new(tui, margin_x: 2)

    inset_lines =
      Component.render(inset, 24) |> Enum.map(&Utils.strip_terminal_sequences/1)

    assert String.starts_with?(Enum.at(inset_lines, 0), "   ❯")

    assert Enum.all?(inset_lines, fn line -> Utils.visible_width(line) == 24 end)

    padded = Composer.new(tui, padding_x: 2, padding_y: 1)

    padded_lines =
      Component.render(padded, 20)
      |> Enum.map(&Utils.strip_terminal_sequences/1)

    assert length(padded_lines) == 4
    assert Enum.at(padded_lines, 0) == String.duplicate(" ", 20)
    assert Enum.at(padded_lines, 3) == String.duplicate(" ", 20)
    assert String.starts_with?(Enum.at(padded_lines, 1), "  ❯")
    assert String.starts_with?(Enum.at(padded_lines, 2), "    ")
    inset_right = Composer.new(tui, padding_right: 2)

    inset_right_lines =
      Component.render(inset_right, 20)
      |> Enum.map(&Utils.strip_terminal_sequences/1)

    assert length(inset_right_lines) == 2

    assert Enum.all?(inset_right_lines, fn line ->
             Utils.visible_width(line) == 20
           end)

    margined = Composer.new(tui, margin_bottom: 1)

    margined_lines =
      Component.render(margined, 20)
      |> Enum.map(&Utils.strip_terminal_sequences/1)

    assert length(margined_lines) == 3
    assert Enum.at(margined_lines, 2) == String.duplicate(" ", 20)
    gapped = Composer.new(tui, footer_gap: 1)

    gapped_lines =
      Component.render(gapped, 20)
      |> Enum.map(&Utils.strip_terminal_sequences/1)

    assert length(gapped_lines) == 3
    assert Enum.at(gapped_lines, 1) == String.duplicate(" ", 20)
  end

  test "child and footer" do
    tui = make_tui()

    composer =
      Composer.new(tui,
        child: layout_text(tui, "hi"),
        footer_left: fn _env -> "L" end,
        footer_right: fn _env -> "R" end,
        padding_right: 2
      )

    raw = Component.render(composer, 30)
    lines = Enum.map(raw, &Utils.strip_terminal_sequences/1)
    assert String.contains?(Enum.at(lines, 0), "hi")
    assert String.starts_with?(Enum.at(lines, 1), "   L")
    assert String.ends_with?(Enum.at(lines, 1), "R  ")

    assert String.contains?(
             Enum.at(raw, 1),
             Theme.bg_code(Theme.panel_bg_color())
           )

    Composer.set_child(composer, layout_text(tui, "yo"))

    updated =
      Component.render(composer, 30)
      |> Enum.map(&Utils.strip_terminal_sequences/1)

    assert String.contains?(Enum.at(updated, 0), "yo")
  end
end
