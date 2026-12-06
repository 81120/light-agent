defmodule AgentTui.EditorTest do
  use ExUnit.Case, async: true

  alias AgentTui.{Editor, Tui, Utils, VirtualTerminal}

  defp make_test_tui, do: Tui.new(VirtualTerminal.new(80, 24))

  defp plain_editor_theme,
    do: %Editor.EditorTheme{et_border_color: fn s -> s end}

  defp check_chunks(name, expected, actual) do
    assert Enum.map(actual, &{&1.tc_text, &1.tc_start_index, &1.tc_end_index}) ==
             expected,
           name
  end

  test "word wrap" do
    check_chunks(
      "simple wrap",
      [{"hello ", 0, 6}, {"world", 6, 11}],
      Editor.word_wrap_line("hello world", 9)
    )

    check_chunks(
      "hard break",
      [{"abc", 0, 3}, {"def", 3, 6}, {"gh", 6, 8}],
      Editor.word_wrap_line("abcdefgh", 3)
    )

    check_chunks(
      "cjk",
      [{"你好", 0, 6}, {"世界", 6, 12}],
      Editor.word_wrap_line("你好世界", 4)
    )

    check_chunks("empty", [{"", 0, 0}], Editor.word_wrap_line("", 10))
  end

  test "scroll border" do
    assert Editor.create_scroll_border("↑", 2, 20) == "───── ↑ 2 more ─────"
    assert Editor.create_scroll_border("↑", 2, 13) == "─ ↑ 2 more ──"
    assert Editor.create_scroll_border("↑", 2, 3) == "..."
  end

  test "typing and submit" do
    tui = make_test_tui()
    e = Editor.new(tui, plain_editor_theme())
    assert Editor.get_text(e) == ""
    Editor.handle_input(e, "abc")
    assert Editor.get_text(e) == "abc"
    Editor.handle_input(e, "\n")
    assert Editor.get_text(e) == "abc\n"
    Editor.handle_input(e, "de")
    submitted = AgentTui.Ref.new(nil)
    Editor.set_on_submit(e, fn text -> AgentTui.Ref.put(submitted, text) end)
    Editor.handle_input(e, "\r")
    assert AgentTui.Ref.get(submitted) == "abc\nde"
    assert Editor.get_text(e) == ""
    Editor.handle_input(e, "x")
    Editor.handle_input(e, "\x7f")
    assert Editor.get_text(e) == ""
    Editor.handle_input(e, "\\")
    Editor.handle_input(e, "\r")
    assert Editor.get_text(e) == "\n"
  end

  test "cursor" do
    tui = make_test_tui()
    e = Editor.new(tui, plain_editor_theme())
    Editor.set_text(e, "hello world")
    Editor.handle_input(e, "\x01")
    Editor.handle_input(e, "\e[3~")
    assert Editor.get_text(e) == "ello world"
    Editor.handle_input(e, "\e[F")
    Editor.handle_input(e, "\x7f")
    assert Editor.get_text(e) == "ello worl"
    Editor.handle_input(e, "\n")
    Editor.handle_input(e, "z")
    Editor.handle_input(e, "\e[A")
    Editor.handle_input(e, "\e[B")
    Editor.handle_input(e, "Z")
    assert Editor.get_text(e) == "ello worl\nzZ"
    Editor.handle_input(e, "\e[H")
    Editor.handle_input(e, "\x7f")
    assert Editor.get_text(e) == "ello worlzZ"
  end

  test "render" do
    tui = make_test_tui()
    e = Editor.new(tui, plain_editor_theme())
    Editor.set_text(e, "hello world")
    lines = Editor.render(e, 10)
    assert length(lines) == 4
    assert Enum.at(lines, 0) == String.duplicate("─", 10)
    assert Enum.at(lines, 3) == String.duplicate("─", 10)
    assert String.contains?(Enum.at(lines, 1), "hello")
    assert String.contains?(Enum.at(lines, 2), "world")
    assert String.contains?(Enum.at(lines, 2), "\e_pi:fc\a")
    refute String.contains?(Enum.at(lines, 1), "\e_pi:fc\a")
    fresh = Editor.new(tui, plain_editor_theme())
    assert length(Editor.render(fresh, 10)) == 3
  end

  test "placeholder" do
    tui = make_test_tui()

    e =
      Editor.new(tui, plain_editor_theme(),
        show_borders: false,
        placeholder: "Type here..."
      )

    lines = Editor.render(e, 20)
    assert length(lines) == 1

    assert String.contains?(
             Utils.strip_terminal_sequences(Enum.at(lines, 0)),
             "Type here..."
           )

    Editor.handle_input(e, "h")
    lines = Editor.render(e, 20)

    refute String.contains?(
             Utils.strip_terminal_sequences(Enum.at(lines, 0)),
             "Type here..."
           )

    assert String.contains?(Enum.at(lines, 0), "h")
  end
end
