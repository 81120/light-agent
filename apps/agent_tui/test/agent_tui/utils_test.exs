defmodule AgentTui.UtilsTest do
  use ExUnit.Case, async: true

  alias AgentTui.Utils

  test "visible_width" do
    assert Utils.visible_width("hello") == 5
    assert Utils.visible_width("héllo") == 5
    assert Utils.visible_width("你好") == 4
    assert Utils.visible_width("\e[31mhello\e[0m") == 5
    assert Utils.visible_width("") == 0
  end

  test "truncate_to_width" do
    assert Utils.truncate_to_width("hello", 8) == "hello"
    assert Utils.truncate_to_width("hello", 5) == "hello"
    assert Utils.truncate_to_width("hello", 8, pad: true) == "hello   "
    assert Utils.truncate_to_width("", 3, pad: true) == "   "

    assert Utils.truncate_to_width("hello world", 7, ellipsis: "") ==
             "hello w\e[0m"

    assert Utils.truncate_to_width("你好", 2, ellipsis: "") == "你\e[0m"
  end

  test "graphemes" do
    assert Utils.graphemes("ab") == ["a", "b"]
    assert Utils.graphemes("hé") == ["h", "é"]
    assert Utils.graphemes("你好") == ["你", "好"]
    assert Utils.graphemes("") == []
  end
end

defmodule AgentTui.WordNavigationTest do
  use ExUnit.Case, async: true

  alias AgentTui.WordNavigation

  test "find word" do
    text = "hello world"
    assert WordNavigation.find_word_backward(text, 11) == 6
    assert WordNavigation.find_word_backward(text, 6) == 0
    assert WordNavigation.find_word_backward(text, 0) == 0
    assert WordNavigation.find_word_forward(text, 0) == 5
    assert WordNavigation.find_word_forward(text, 5) == 11
    assert WordNavigation.find_word_forward(text, 11) == 11
  end
end

defmodule AgentTui.KeybindingsTest do
  use ExUnit.Case, async: true

  alias AgentTui.Keybindings

  test "matches" do
    assert Keybindings.matches("\e[D", "tui.editor.cursorLeft")
    assert Keybindings.matches("\x02", "tui.editor.cursorLeft")
    assert Keybindings.matches("\r", "tui.input.submit")
    assert Keybindings.matches("\e", "tui.select.cancel")
    assert Keybindings.matches("\x03", "tui.input.copy")
    refute Keybindings.matches("\r", "no.such.binding")
    refute Keybindings.matches("\e[A", "tui.editor.cursorDown")
    assert Keybindings.get_select_page_index("\e[6~", 0, 10, 5) == 5
    assert Keybindings.get_select_page_index("\e[5~", 7, 10, 5) == 2
    assert Keybindings.get_select_page_index("x", 0, 10, 5) == nil
  end
end
