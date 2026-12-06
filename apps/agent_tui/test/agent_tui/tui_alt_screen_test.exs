defmodule AgentTui.TuiAltScreenTest do
  use ExUnit.Case, async: true

  alias AgentTui.{
    Box,
    Composer,
    Editor,
    Layout,
    ScrollView,
    Text,
    Theme,
    Tui,
    TuiAltScreen,
    Utils,
    VirtualTerminal
  }

  defmodule InputRecorder do
    def new do
      AgentTui.Component.new(__MODULE__, %{received: AgentTui.Ref.new("")})
    end

    def render(_component, _width), do: []

    def handle_input(component, data) do
      %{received: ref} = AgentTui.Component.state(component)
      AgentTui.Ref.update(ref, &(&1 <> data))
    end

    def received(component) do
      AgentTui.Ref.get(AgentTui.Component.state(component).received)
    end
  end

  defp make_vt(width, height), do: VirtualTerminal.new(width, height)

  defp layout_text(s), do: Text.new(text_value: s, padding_x: 0, padding_y: 0)

  defp plain_editor_theme,
    do: %Editor.EditorTheme{et_border_color: fn s -> s end}

  defp count_occurrences(s, sub) do
    length(String.split(s, sub)) - 1
  end

  test "enter exit" do
    vt = make_vt(40, 12)
    t = TuiAltScreen.new(vt)
    Tui.start(t)
    Tui.stop(t)
    out = VirtualTerminal.get_output(vt)
    assert String.contains?(out, "\e[?1049h")
    assert String.contains?(out, "\e[?1049l")
    enter = byte_size(String.split(out, "\e[?1049h") |> hd())
    exit = byte_size(String.split(out, "\e[?1049l") |> hd())
    assert enter < exit
    assert String.contains?(out, "\e[?7h")
  end

  test "render" do
    vt = make_vt(40, 12)
    t = TuiAltScreen.new(vt)
    text = Text.new(text_value: "hello", padding_x: 0, padding_y: 0)
    TuiAltScreen.set_layout_tree(t, {:leaf, text})
    Tui.start(t)
    Tui.render_now(t)
    out = VirtualTerminal.get_output(vt)
    assert String.contains?(out, "\e[2J")
    assert String.contains?(out, "\e[1;1H\e[2K")
    assert String.contains?(out, "hello")
    assert count_occurrences(out, "\e[2K") == 12
    VirtualTerminal.clear_output(vt)
    Text.set_text(text, "world")
    Tui.render_now(t)
    out = VirtualTerminal.get_output(vt)
    assert String.contains?(out, "world")
    assert count_occurrences(out, "\e[2K") == 1
    Tui.stop(t)
  end

  test "default style" do
    vt = make_vt(20, 3)
    t = TuiAltScreen.new(vt)
    text = Text.new(text_value: "hi", padding_x: 0, padding_y: 0)
    TuiAltScreen.set_default_style(t, Theme.default_style())
    TuiAltScreen.set_layout_tree(t, {:leaf, text})
    Tui.start(t)
    Tui.render_now(t)
    out = VirtualTerminal.get_output(vt)
    assert String.contains?(out, Theme.bg_code(Theme.default_bg_color()))
    assert String.contains?(out, Theme.fg_code(Theme.default_fg_color()))
    assert count_occurrences(out, Theme.bg_code(Theme.default_bg_color())) == 6
    Tui.stop(t)
  end

  test "scroll keys" do
    vt = make_vt(40, 12)
    t = TuiAltScreen.new(vt)
    content = Enum.map_join(0..19, "\n", &"line#{&1}")
    sv = ScrollView.new()

    TuiAltScreen.set_layout_tree(
      t,
      {:scroll, {:leaf, layout_text(content)}, sv}
    )

    Tui.start(t)
    Tui.render_now(t)
    assert ScrollView.scroll_top(sv) == 8
    VirtualTerminal.inject_input(vt, "\e[5~")
    assert ScrollView.scroll_top(sv) == 0
    VirtualTerminal.inject_input(vt, "\e[6~")
    assert ScrollView.scroll_top(sv) == 8
    TuiAltScreen.set_scroll_keys_enabled(t, false)
    VirtualTerminal.inject_input(vt, "\e[5~")
    assert ScrollView.scroll_top(sv) == 8
    TuiAltScreen.set_scroll_keys_enabled(t, true)
    VirtualTerminal.inject_input(vt, "\e[1;5H")
    assert ScrollView.scroll_top(sv) == 0
    VirtualTerminal.inject_input(vt, "\e[1;5F")
    assert ScrollView.scroll_top(sv) == 8
  end

  test "chat layout scroll" do
    vt = make_vt(60, 20)
    t = TuiAltScreen.new(vt)
    content = Enum.map_join(0..59, "\n", &"msg#{&1}")
    sv = ScrollView.new()
    transcript_box = Box.new(padding_x: 2, padding_y: 1)
    Box.add_child(transcript_box, layout_text(content))
    editor = Editor.new(t, plain_editor_theme(), show_borders: false)
    composer = Composer.new(child: editor)

    TuiAltScreen.set_layout_tree(
      t,
      {:hstack, 1,
       [
         {{:vstack, 0,
           [
             {{:scroll, {:leaf, transcript_box}, sv},
              Layout.opts(grow: 1, basis: 1)},
             {{:leaf, composer}, Layout.default_opts()}
           ]}, Layout.opts(grow: 1, basis: 1)},
         {{:leaf, layout_text("sidebar")}, Layout.opts(basis: 20, shrink: 0)}
       ]}
    )

    Tui.set_focus(t, editor)
    Tui.start(t)
    Tui.render_now(t)
    assert ScrollView.content_height(sv) > ScrollView.viewport_height(sv)
    bottom_top = ScrollView.content_height(sv) - ScrollView.viewport_height(sv)
    assert ScrollView.scroll_top(sv) == bottom_top
    VirtualTerminal.inject_input(vt, "\e[5~")

    assert ScrollView.scroll_top(sv) ==
             max(0, bottom_top - (ScrollView.viewport_height(sv) - 4))

    VirtualTerminal.inject_input(vt, "\e[1;5H")
    Tui.render_now(t)
    assert ScrollView.scroll_top(sv) == 0

    assert String.contains?(
             Utils.strip_terminal_sequences(VirtualTerminal.get_output(vt)),
             "msg0"
           )

    VirtualTerminal.inject_input(vt, "\e[1;5F")
    assert ScrollView.scroll_top(sv) == bottom_top
  end

  test "mouse wheel" do
    vt = make_vt(40, 12)
    t = TuiAltScreen.new(vt)
    content = Enum.map_join(0..19, "\n", &"line#{&1}")
    sv = ScrollView.new()

    TuiAltScreen.set_layout_tree(
      t,
      {:scroll, {:leaf, layout_text(content)}, sv}
    )

    recorder = InputRecorder.new()
    Tui.set_focus(t, recorder)
    Tui.start(t)
    Tui.render_now(t)
    out = VirtualTerminal.get_output(vt)
    assert String.contains?(out, "\e[?1000h\e[?1006h")
    bottom_top = ScrollView.content_height(sv) - ScrollView.viewport_height(sv)
    VirtualTerminal.inject_input(vt, "\e[<64;5;3M")
    assert ScrollView.scroll_top(sv) == max(0, bottom_top - 3)
    VirtualTerminal.inject_input(vt, "\e[<65;5;3M")
    assert ScrollView.scroll_top(sv) == bottom_top
    VirtualTerminal.inject_input(vt, "\e[<64;5;3m")
    assert ScrollView.scroll_top(sv) == bottom_top
    VirtualTerminal.inject_input(vt, "\e[<0;5;3M")
    assert InputRecorder.received(recorder) == ""
    VirtualTerminal.inject_input(vt, "\e[<65;5;3M")
    assert ScrollView.scroll_top(sv) == bottom_top
    VirtualTerminal.inject_input(vt, "\e[M`!!")
    assert ScrollView.scroll_top(sv) == max(0, bottom_top - 3)
    VirtualTerminal.inject_input(vt, "\e[Ma!!")
    assert ScrollView.scroll_top(sv) == bottom_top
    VirtualTerminal.inject_input(vt, "\e[M !!")
    assert InputRecorder.received(recorder) == ""
    VirtualTerminal.inject_input(vt, "x")
    assert InputRecorder.received(recorder) == "x"
    Tui.stop(t)

    assert String.contains?(
             VirtualTerminal.get_output(vt),
             "\e[?1006l\e[?1000l"
           )
  end
end
