defmodule AgentTui.ComponentsTest do
  use ExUnit.Case, async: true

  alias AgentTui.{
    Box,
    Component,
    Loader,
    SelectList,
    Spacer,
    Text,
    Theme,
    Tui,
    Utils,
    VirtualTerminal
  }

  defp make_tui do
    {:ok, vt} = VirtualTerminal.start_link(80, 24)
    {:ok, tui} = Tui.start_link(vt)
    tui
  end

  test "spacer" do
    tui = make_tui()
    s = Spacer.new(tui, lines: 2)
    lines = Component.render(s, 10)
    assert length(lines) == 2
    assert Enum.at(lines, 0) == ""
    Spacer.set_lines(s, 3)
    assert length(Component.render(s, 10)) == 3
  end

  test "text render" do
    tui = make_tui()

    t = Text.new(tui, text_value: "hello world", padding_x: 1, padding_y: 1)
    lines = Component.render(t, 10)
    assert length(lines) == 4
    assert Enum.at(lines, 0) == "          "
    assert Enum.at(lines, 1) == " hello    "
    assert Enum.at(lines, 2) == " world    "
    assert Enum.at(lines, 3) == "          "
    empty = Text.new(tui, text_value: "")
    assert Component.render(empty, 10) == []
  end

  test "text cache" do
    tui = make_tui()
    t = Text.new(tui, text_value: "hello")
    a = Component.render(t, 10)
    b = Component.render(t, 10)
    assert b == a
    assert Component.state(t).cached_lines == a
    assert Component.state(t).cached_width == 10
    Text.set_text(t, "hello")
    assert Component.render(t, 10) == b
    assert Component.state(t).cached_lines == b
    Text.set_text(t, "world")
    refute Component.render(t, 10) == b
    assert Component.state(t).cached_lines != b
  end

  test "box" do
    tui = make_tui()
    b = Box.new(tui, padding_x: 1, padding_y: 1)
    assert Box.children(b) == []
    Box.add_child(b, Spacer.new(tui, lines: 2))
    lines = Component.render(b, 10)
    assert length(lines) == 4
    Enum.each(lines, fn line -> assert line == "          " end)
    assert Component.render(b, 10) == lines
    assert Component.state(b).cache.lines == lines
    Box.set_padding_x(b, 2)
    assert Component.state(b).cache == nil
    assert Component.render(b, 10) == lines
    assert Component.state(b).cache.lines == lines
    assert length(Box.children(b)) == 1
  end

  defp select_theme do
    %SelectList.SelectListTheme{
      selected_prefix: fn s -> s end,
      selected_text: fn s -> s end,
      description: fn s -> s end,
      scroll_info: fn s -> s end,
      no_match: fn s -> s end
    }
  end

  defp make_select_items do
    Enum.map(0..9, fn i ->
      %SelectList.SelectItem{value: "item#{i}", label: "", description: nil}
    end)
  end

  defp check_selected(name, expected, sl) do
    case SelectList.get_selected_item(sl) do
      %{value: value} -> assert value == expected, name
      nil -> flunk("#{name}: no selected item")
    end
  end

  test "select list" do
    tui = make_tui()
    sl = SelectList.new(tui, make_select_items(), 3, select_theme())
    lines = Component.render(sl, 20)
    assert length(lines) == 4
    assert Enum.at(lines, 0) == "→ item0"
    assert Enum.at(lines, 1) == "  item1"
    assert Enum.at(lines, 3) == "  (1/10)"
    Component.handle_input(sl, "\e[B")
    check_selected("down", "item1", sl)
    Component.handle_input(sl, "\e[A")
    check_selected("back up", "item0", sl)
    Component.handle_input(sl, "\e[A")
    check_selected("wrap to last", "item9", sl)
    Component.handle_input(sl, "\e[5~")
    check_selected("page up", "item6", sl)
    parent = self()

    SelectList.set_on_select(sl, fn item ->
      send(parent, {:chosen, item.value})
    end)

    Component.handle_input(sl, "\r")
    assert_received {:chosen, "item6"}
    SelectList.set_on_cancel(sl, fn -> send(parent, :cancelled) end)
    Component.handle_input(sl, "\e")
    assert_received :cancelled
    SelectList.set_filter(sl, "item1")
    check_selected("filter resets selection", "item1", sl)
    assert length(Component.render(sl, 20)) == 1
    SelectList.set_filter(sl, "zzz")
    assert Enum.at(Component.render(sl, 20), 0) == "  No matching commands"
  end

  test "loader render" do
    tui = make_tui()
    l = Loader.new(tui, fn s -> s end, fn s -> s end, message: "Working")
    lines = Component.render(l, 20)
    assert length(lines) == 2
    assert Enum.at(lines, 0) == ""
    assert String.contains?(Enum.at(lines, 1), "Working")
    assert Utils.visible_width(Enum.at(lines, 1)) == 20
    Loader.set_message(l, "Done")
    assert String.contains?(Enum.at(Component.render(l, 20), 1), "Done")

    Loader.set_indicator(l, %Loader.Indicator{
      frames: ["x"],
      interval_ms: 100
    })

    assert String.contains?(Enum.at(Component.render(l, 20), 1), "x Done")
  end

  test "loader static record" do
    tui = make_tui()
    l = Loader.new(tui, &Theme.yellow/1, &Theme.dim/1, message: "Thinking...")
    Loader.set_indicator(l, %Loader.Indicator{frames: [], interval_ms: 0})
    Loader.set_message(l, Theme.yellow("✻") <> Theme.dim(" Thought (2s)"))
    lines = Component.render(l, 30)
    plain = Utils.strip_terminal_sequences(Enum.at(lines, 1))
    assert String.contains?(plain, "✻ Thought (2s)")

    refute Enum.any?(Loader.default_frames(), fn frame ->
             String.contains?(plain, frame)
           end)

    assert Utils.visible_width(Enum.at(lines, 1)) == 30
  end
end
