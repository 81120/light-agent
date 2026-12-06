defmodule AgentTui.Keybindings do
  alias AgentTui.Keys

  @bindings [
    {"tui.editor.cursorUp", ["up"]},
    {"tui.editor.cursorDown", ["down"]},
    {"tui.editor.cursorLeft", ["left", "ctrl+b"]},
    {"tui.editor.cursorRight", ["right", "ctrl+f"]},
    {"tui.editor.cursorWordLeft", ["alt+left", "ctrl+left", "alt+b"]},
    {"tui.editor.cursorWordRight", ["alt+right", "ctrl+right", "alt+f"]},
    {"tui.editor.cursorLineStart", ["home", "ctrl+a"]},
    {"tui.editor.cursorLineEnd", ["end", "ctrl+e"]},
    {"tui.editor.jumpForward", ["ctrl+]"]},
    {"tui.editor.jumpBackward", ["ctrl+alt+]"]},
    {"tui.editor.pageUp", ["pageup", "ctrl+pageup"]},
    {"tui.editor.pageDown", ["pagedown", "ctrl+pagedown"]},
    {"tui.editor.deleteCharBackward", ["backspace"]},
    {"tui.editor.deleteCharForward", ["delete", "ctrl+d"]},
    {"tui.editor.deleteWordBackward", ["ctrl+w", "alt+backspace"]},
    {"tui.editor.deleteWordForward", ["alt+d", "alt+delete"]},
    {"tui.editor.deleteToLineStart", ["ctrl+u"]},
    {"tui.editor.deleteToLineEnd", ["ctrl+k"]},
    {"tui.input.newLine", ["shift+enter", "ctrl+j"]},
    {"tui.input.submit", ["enter"]},
    {"tui.input.copy", ["ctrl+c"]},
    {"tui.select.up", ["up"]},
    {"tui.select.down", ["down"]},
    {"tui.select.pageUp", ["pageup"]},
    {"tui.select.pageDown", ["pagedown"]},
    {"tui.select.confirm", ["enter"]},
    {"tui.select.cancel", ["escape", "ctrl+c"]},
    {"tui.altScreen.pageUp", ["pageup"]},
    {"tui.altScreen.pageDown", ["pagedown"]},
    {"tui.altScreen.top", ["ctrl+home"]},
    {"tui.altScreen.bottom", ["ctrl+end"]}
  ]

  def bindings do
    @bindings
  end

  def matches(data, keybinding) do
    case List.keyfind(@bindings, keybinding, 0) do
      {^keybinding, keys} -> Enum.any?(keys, &Keys.matches_key(data, &1))
      nil -> false
    end
  end

  def get_select_page_index(data, selected_index, item_count, page_size) do
    cond do
      matches(data, "tui.select.pageUp") ->
        max(0, min(item_count - 1, selected_index - page_size))

      matches(data, "tui.select.pageDown") ->
        max(0, min(item_count - 1, selected_index + page_size))

      true ->
        nil
    end
  end
end
