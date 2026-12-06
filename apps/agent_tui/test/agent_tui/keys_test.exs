defmodule AgentTui.KeysTest do
  use ExUnit.Case, async: true

  alias AgentTui.Keys

  defp check_matches(data, key_id, expected) do
    assert Keys.matches_key(data, key_id) == expected,
           "matches_key #{inspect(data)} #{key_id}"
  end

  test "matches basics" do
    check_matches("\e", "escape", true)
    check_matches("\r", "enter", true)
    check_matches("\n", "enter", true)
    check_matches("\eOM", "enter", true)
    check_matches("\t", "tab", true)
    check_matches("\x7f", "backspace", true)
    check_matches(" ", "space", true)
    check_matches("\0", "ctrl+space", true)
    check_matches("a", "a", true)
    check_matches("A", "shift+a", true)
    check_matches("\e[A", "up", true)
    check_matches("\e[B", "down", true)
    check_matches("\e[C", "right", true)
    check_matches("\e[D", "left", true)
    check_matches("\eOA", "up", true)
    check_matches("\eOH", "home", true)
    check_matches("\eOF", "end", true)
    check_matches("\e[3~", "delete", true)
    check_matches("\e[5~", "pageup", true)
    check_matches("\e[6~", "pagedown", true)
    check_matches("\e[2~", "insert", true)
    check_matches("\eOP", "f1", true)
    check_matches("\e[11~", "f1", true)
    check_matches("\e[[A", "f1", true)
    check_matches("\e[24~", "f12", true)
  end

  test "matches modifiers" do
    check_matches("\x03", "ctrl+c", true)
    check_matches("\x01", "ctrl+a", true)
    check_matches("\x1c", "ctrl+\\", true)
    check_matches("\ea", "alt+a", true)
    check_matches("\eb", "alt+b", true)
    check_matches("\e\x7f", "alt+backspace", true)
    check_matches("\e\r", "alt+enter", true)
    check_matches("\e ", "alt+space", true)
    check_matches("\ep", "alt+up", true)
    check_matches("\en", "alt+down", true)
    check_matches("\eb", "alt+left", true)
    check_matches("\ef", "alt+right", true)
    check_matches("\e[1;5D", "ctrl+left", true)
    check_matches("\e[1;5C", "ctrl+right", true)
    check_matches("\e[1;2A", "shift+up", true)
    check_matches("\e[1;3B", "alt+down", true)
    check_matches("\e[Z", "shift+tab", true)
    check_matches("\e[3;5~", "ctrl+delete", true)
    check_matches("\e[5;2~", "shift+pageup", true)
    check_matches("\e[6;3~", "alt+pagedown", true)
    check_matches("\e[27;5;99~", "ctrl+c", true)
    check_matches("\e[27;1;97~", "a", true)
    check_matches("\e\x03", "ctrl+alt+c", true)
    check_matches("\e[A", "down", false)
    check_matches("b", "a", false)
    check_matches("\x03", "ctrl+d", false)
    check_matches("\e[1;5D", "ctrl+right", false)
  end

  test "parse_key" do
    assert Keys.parse_key("x") == "x"
    assert Keys.parse_key("\e") == "escape"
    assert Keys.parse_key("\r") == "enter"
    assert Keys.parse_key("\t") == "tab"
    assert Keys.parse_key("\x7f") == "backspace"
    assert Keys.parse_key(" ") == "space"
    assert Keys.parse_key("\0") == "ctrl+space"
    assert Keys.parse_key("\x03") == "ctrl+c"
    assert Keys.parse_key("\e[Z") == "shift+tab"
    assert Keys.parse_key("\e[A") == "up"
    assert Keys.parse_key("\e[3;5~") == "ctrl+delete"
    assert Keys.parse_key("\e[1;2D") == "shift+left"
    assert Keys.parse_key("\e[1;5A") == "ctrl+up"
    assert Keys.parse_key("\e[27;5;99~") == "ctrl+c"
    assert Keys.parse_key("\e[27;2;65~") == "shift+a"
    assert Keys.parse_key("\e\x03") == "ctrl+alt+c"
    assert Keys.parse_key("\e\e") == "ctrl+alt+["
    assert Keys.parse_key("\ea") == "alt+a"
    assert Keys.parse_key("A") == "A"
    assert Keys.parse_key("\e[\e[") == nil
    assert Keys.parse_key("") == nil
  end

  test "decode_printable_key" do
    assert Keys.decode_printable_key("\e[27;1;97~") == "a"
    assert Keys.decode_printable_key("\e[27;2;65~") == "A"
    assert Keys.decode_printable_key("\e[27;5;97~") == nil
    assert Keys.decode_printable_key("x") == nil
  end

  test "parse_key_id" do
    parsed = Keys.parse_key_id("ctrl+shift+a")
    assert parsed.pk_key == "a"
    assert parsed.pk_ctrl == true
    assert parsed.pk_shift == true
    assert parsed.pk_alt == false
    assert parsed.pk_super == false

    parsed = Keys.parse_key_id("ALT+SPACE")
    assert parsed.pk_key == "space"
    assert parsed.pk_alt == true
    assert parsed.pk_ctrl == false

    assert Keys.parse_key_id("") == nil
    assert Keys.parse_key_id("hyper+a") == nil
  end
end
