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
    TruncatedText,
    Tui,
    Utils,
    VirtualTerminal
  }

  defp make_test_tui, do: Tui.new(VirtualTerminal.new(80, 24))

  test "spacer" do
    s = Spacer.new(lines: 2)
    lines = Component.render(s, 10)
    assert length(lines) == 2
    assert Enum.at(lines, 0) == ""
    Spacer.set_lines(s, 3)
    assert length(Component.render(s, 10)) == 3
  end

  test "text render" do
    t = Text.new(text_value: "hello world", padding_x: 1, padding_y: 1)
    lines = Component.render(t, 10)
    assert length(lines) == 4
    assert Enum.at(lines, 0) == "          "
    assert Enum.at(lines, 1) == " hello    "
    assert Enum.at(lines, 2) == " world    "
    assert Enum.at(lines, 3) == "          "
    empty = Text.new(text_value: "")
    assert Component.render(empty, 10) == []
  end

  test "text cache" do
    t = Text.new(text_value: "hello")
    a = Text.render(t, 10)
    b = Text.render(t, 10)
    assert b == a
    assert Component.state(t).cached_lines == a
    assert Component.state(t).cached_width == 10
    Text.set_text(t, "hello")
    assert Text.render(t, 10) == b
    assert Component.state(t).cached_lines == b
    Text.set_text(t, "world")
    refute Text.render(t, 10) == b
    assert Component.state(t).cached_lines != b
  end

  test "truncated text" do
    t = TruncatedText.new("hello world")
    lines = Component.render(t, 10)
    assert length(lines) == 1
    assert Enum.at(lines, 0) == "hello w\e[0m...\e[0m"
    short = TruncatedText.new("hi")
    assert Enum.at(Component.render(short, 10), 0) == "hi        "
  end

  test "box" do
    b = Box.new(padding_x: 1, padding_y: 1)
    assert Box.children(b) == []
    Box.add_child(b, Spacer.new(lines: 2))
    lines = Box.render(b, 10)
    assert length(lines) == 4
    Enum.each(lines, fn line -> assert line == "          " end)
    assert Box.render(b, 10) == lines
    assert Component.state(b).cache.bc_lines == lines
    Box.set_padding_x(b, 2)
    assert Component.state(b).cache == nil
    assert Box.render(b, 10) == lines
    assert Component.state(b).cache.bc_lines == lines
    assert length(Box.children(b)) == 1
  end

  defp select_theme do
    %SelectList.SelectListTheme{
      sl_selected_prefix: fn s -> s end,
      sl_selected_text: fn s -> s end,
      sl_description: fn s -> s end,
      sl_scroll_info: fn s -> s end,
      sl_no_match: fn s -> s end
    }
  end

  defp make_select_items do
    Enum.map(0..9, fn i ->
      %SelectList.SelectItem{
        si_value: "item#{i}",
        si_label: "",
        si_description: nil
      }
    end)
  end

  defp check_selected(name, expected, sl) do
    case SelectList.get_selected_item(sl) do
      %{si_value: value} -> assert value == expected, name
      nil -> flunk("#{name}: no selected item")
    end
  end

  test "select list" do
    sl = SelectList.new(make_select_items(), 3, select_theme())
    lines = SelectList.render(sl, 20)
    assert length(lines) == 4
    assert Enum.at(lines, 0) == "→ item0"
    assert Enum.at(lines, 1) == "  item1"
    assert Enum.at(lines, 3) == "  (1/10)"
    SelectList.handle_input(sl, "\e[B")
    check_selected("down", "item1", sl)
    SelectList.handle_input(sl, "\e[A")
    check_selected("back up", "item0", sl)
    SelectList.handle_input(sl, "\e[A")
    check_selected("wrap to last", "item9", sl)
    SelectList.handle_input(sl, "\e[5~")
    check_selected("page up", "item6", sl)
    chosen = AgentTui.Ref.new(nil)

    SelectList.set_on_select(sl, fn item ->
      AgentTui.Ref.put(chosen, item.si_value)
    end)

    SelectList.handle_input(sl, "\r")
    assert AgentTui.Ref.get(chosen) == "item6"
    cancelled = AgentTui.Ref.new(false)
    SelectList.set_on_cancel(sl, fn -> AgentTui.Ref.put(cancelled, true) end)
    SelectList.handle_input(sl, "\e")
    assert AgentTui.Ref.get(cancelled) == true
    SelectList.set_filter(sl, "item1")
    check_selected("filter resets selection", "item1", sl)
    assert length(SelectList.render(sl, 20)) == 1
    SelectList.set_filter(sl, "zzz")
    assert Enum.at(SelectList.render(sl, 20), 0) == "  No matching commands"
  end

  test "loader render" do
    tui = make_test_tui()
    l = Loader.new(tui, fn s -> s end, fn s -> s end, message: "Working")
    lines = Loader.render(l, 20)
    assert length(lines) == 2
    assert Enum.at(lines, 0) == ""
    assert String.contains?(Enum.at(lines, 1), "Working")
    assert Utils.visible_width(Enum.at(lines, 1)) == 20
    Loader.set_message(l, "Done")
    assert String.contains?(Enum.at(Loader.render(l, 20), 1), "Done")

    Loader.set_indicator(l, %Loader.Indicator{
      li_frames: ["x"],
      li_interval_ms: 100
    })

    assert String.contains?(Enum.at(Loader.render(l, 20), 1), "x Done")
  end

  test "loader static record" do
    tui = make_test_tui()
    l = Loader.new(tui, &Theme.yellow/1, &Theme.dim/1, message: "Thinking...")
    Loader.set_indicator(l, %Loader.Indicator{li_frames: [], li_interval_ms: 0})
    Loader.set_message(l, Theme.yellow("✻") <> Theme.dim(" Thought (2s)"))
    lines = Loader.render(l, 30)
    plain = Utils.strip_terminal_sequences(Enum.at(lines, 1))
    assert String.contains?(plain, "✻ Thought (2s)")

    refute Enum.any?(Loader.default_frames(), fn frame ->
             String.contains?(plain, frame)
           end)

    assert Utils.visible_width(Enum.at(lines, 1)) == 30
  end
end
