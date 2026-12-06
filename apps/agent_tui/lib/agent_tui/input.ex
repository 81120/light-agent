defmodule AgentTui.Input do
  alias AgentTui.{Component, Keybindings, Markdown, Tui, Utils, WordNavigation}

  defstruct value: "",
            cursor: 0,
            prompt: "> ",
            placeholder: "",
            placeholder_style: nil,
            focused: false,
            on_submit: nil,
            on_escape: nil,
            paste_buffer: "",
            is_in_paste: false

  @paste_start "\e[200~"
  @paste_end "\e[201~"

  def init(opts \\ []) do
    %__MODULE__{
      prompt: Keyword.get(opts, :prompt, "> "),
      placeholder: Keyword.get(opts, :placeholder, ""),
      placeholder_style: Keyword.get(opts, :placeholder_style) || fn s -> s end
    }
  end

  def new(tui, opts \\ []), do: Tui.register(tui, __MODULE__, opts)

  def get_value(component), do: Component.state(component).value

  def set_value(component, new_value) do
    Component.update(component, fn s ->
      %{s | value: new_value, cursor: min(s.cursor, byte_size(new_value))}
    end)
  end

  def set_on_submit(component, f),
    do: Component.update(component, &%{&1 | on_submit: f})

  def set_on_escape(component, f),
    do: Component.update(component, &%{&1 | on_escape: f})

  def set_focused(s, focused), do: %{s | focused: focused}

  def handle_input(s, data, _env) do
    {s, data} =
      if Markdown.find_sub(data, @paste_start, 0) do
        {%{s | is_in_paste: true, paste_buffer: ""},
         String.replace(data, @paste_start, "")}
      else
        {s, data}
      end

    if s.is_in_paste, do: handle_paste_input(s, data), else: handle_key(s, data)
  end

  defp handle_paste_input(s, data) do
    paste_buffer = s.paste_buffer <> data

    if end_index = Markdown.find_sub(paste_buffer, @paste_end, 0) do
      paste_content = binary_part(paste_buffer, 0, end_index)
      s = handle_paste(s, paste_content)

      remaining =
        binary_part(
          paste_buffer,
          end_index + byte_size(@paste_end),
          byte_size(paste_buffer) - end_index - byte_size(@paste_end)
        )

      s = %{s | is_in_paste: false, paste_buffer: ""}

      if byte_size(remaining) > 0 do
        handle_input(s, remaining, nil)
      else
        s
      end
    else
      %{s | paste_buffer: paste_buffer}
    end
  end

  defp handle_key(s, data) do
    cond do
      Keybindings.matches(data, "tui.select.cancel") ->
        if is_function(s.on_escape), do: s.on_escape.()
        s

      Keybindings.matches(data, "tui.input.submit") or data == "\n" ->
        if is_function(s.on_submit), do: s.on_submit.(s.value)
        s

      Keybindings.matches(data, "tui.editor.deleteCharBackward") ->
        handle_backspace(s)

      Keybindings.matches(data, "tui.editor.deleteCharForward") ->
        handle_forward_delete(s)

      Keybindings.matches(data, "tui.editor.deleteWordBackward") ->
        delete_word_backwards(s)

      Keybindings.matches(data, "tui.editor.deleteWordForward") ->
        delete_word_forward(s)

      Keybindings.matches(data, "tui.editor.deleteToLineStart") ->
        delete_to_line_start(s)

      Keybindings.matches(data, "tui.editor.deleteToLineEnd") ->
        delete_to_line_end(s)

      Keybindings.matches(data, "tui.editor.cursorLeft") ->
        if s.cursor > 0 do
          before_cursor = binary_part(s.value, 0, s.cursor)

          case Enum.reverse(Utils.graphemes(before_cursor)) do
            [last_grapheme | _] ->
              %{s | cursor: s.cursor - byte_size(last_grapheme)}

            [] ->
              %{s | cursor: s.cursor - 1}
          end
        else
          s
        end

      Keybindings.matches(data, "tui.editor.cursorRight") ->
        if s.cursor < byte_size(s.value) do
          after_cursor =
            binary_part(s.value, s.cursor, byte_size(s.value) - s.cursor)

          case Utils.graphemes(after_cursor) do
            [first_grapheme | _] ->
              %{s | cursor: s.cursor + byte_size(first_grapheme)}

            [] ->
              %{s | cursor: s.cursor + 1}
          end
        else
          s
        end

      Keybindings.matches(data, "tui.editor.cursorLineStart") ->
        %{s | cursor: 0}

      Keybindings.matches(data, "tui.editor.cursorLineEnd") ->
        %{s | cursor: byte_size(s.value)}

      Keybindings.matches(data, "tui.editor.cursorWordLeft") ->
        if s.cursor > 0 do
          %{s | cursor: WordNavigation.find_word_backward(s.value, s.cursor)}
        else
          s
        end

      Keybindings.matches(data, "tui.editor.cursorWordRight") ->
        if s.cursor < byte_size(s.value) do
          %{s | cursor: WordNavigation.find_word_forward(s.value, s.cursor)}
        else
          s
        end

      true ->
        if has_control_chars?(data), do: s, else: insert_character(s, data)
    end
  end

  defp has_control_chars?(data) do
    Enum.any?(Utils.graphemes(data), fn ch ->
      case Utils.decode_uchars(ch) do
        [u | _] ->
          code = u
          code < 32 or code == 0x7F or (code >= 0x80 and code <= 0x9F)

        [] ->
          false
      end
    end)
  end

  defp insert_character(s, char) do
    value =
      binary_part(s.value, 0, s.cursor) <>
        char <> binary_part(s.value, s.cursor, byte_size(s.value) - s.cursor)

    %{s | value: value, cursor: s.cursor + byte_size(char)}
  end

  defp handle_backspace(s) do
    if s.cursor > 0 do
      before_cursor = binary_part(s.value, 0, s.cursor)

      grapheme_length =
        case Enum.reverse(Utils.graphemes(before_cursor)) do
          [last_grapheme | _] -> byte_size(last_grapheme)
          [] -> 1
        end

      value =
        binary_part(s.value, 0, s.cursor - grapheme_length) <>
          binary_part(s.value, s.cursor, byte_size(s.value) - s.cursor)

      %{s | value: value, cursor: s.cursor - grapheme_length}
    else
      s
    end
  end

  defp handle_forward_delete(s) do
    if s.cursor < byte_size(s.value) do
      after_cursor =
        binary_part(s.value, s.cursor, byte_size(s.value) - s.cursor)

      grapheme_length =
        case Utils.graphemes(after_cursor) do
          [first_grapheme | _] -> byte_size(first_grapheme)
          [] -> 1
        end

      value =
        binary_part(s.value, 0, s.cursor) <>
          binary_part(
            s.value,
            s.cursor + grapheme_length,
            byte_size(s.value) - s.cursor - grapheme_length
          )

      %{s | value: value}
    else
      s
    end
  end

  defp delete_to_line_start(s) do
    if s.cursor > 0 do
      %{
        s
        | value: binary_part(s.value, s.cursor, byte_size(s.value) - s.cursor),
          cursor: 0
      }
    else
      s
    end
  end

  defp delete_to_line_end(s) do
    if s.cursor < byte_size(s.value) do
      %{s | value: binary_part(s.value, 0, s.cursor)}
    else
      s
    end
  end

  defp delete_word_backwards(s) do
    if s.cursor > 0 do
      old_cursor = s.cursor
      delete_from = WordNavigation.find_word_backward(s.value, s.cursor)

      value =
        binary_part(s.value, 0, delete_from) <>
          binary_part(s.value, old_cursor, byte_size(s.value) - old_cursor)

      %{s | value: value, cursor: delete_from}
    else
      s
    end
  end

  defp delete_word_forward(s) do
    if s.cursor < byte_size(s.value) do
      old_cursor = s.cursor
      delete_to = WordNavigation.find_word_forward(s.value, s.cursor)

      value =
        binary_part(s.value, 0, old_cursor) <>
          binary_part(s.value, delete_to, byte_size(s.value) - delete_to)

      %{s | value: value}
    else
      s
    end
  end

  defp handle_paste(s, pasted_text) do
    clean_text = String.replace(pasted_text, ["\r", "\n", "\t"], "    ")

    value =
      binary_part(s.value, 0, s.cursor) <>
        clean_text <>
        binary_part(s.value, s.cursor, byte_size(s.value) - s.cursor)

    %{s | value: value, cursor: s.cursor + byte_size(clean_text)}
  end

  def render(s, width, _env) do
    available_width = width - Utils.visible_width(s.prompt)

    cond do
      available_width <= 0 ->
        {[Utils.truncate_to_width(s.prompt, width, ellipsis: "")], s}

      s.value == "" and s.placeholder != "" ->
        placeholder_text =
          Utils.truncate_to_width(s.placeholder, available_width, ellipsis: "")

        case Utils.graphemes(placeholder_text) do
          [at_cursor | _] ->
            after_cursor =
              binary_part(
                placeholder_text,
                byte_size(at_cursor),
                byte_size(placeholder_text) - byte_size(at_cursor)
              )

            marker = if s.focused, do: Tui.cursor_marker(), else: ""

            cursor_char =
              Tui.render_fake_cursor(s.placeholder_style.(at_cursor))

            text_with_cursor =
              marker <> cursor_char <> s.placeholder_style.(after_cursor)

            padding =
              String.duplicate(
                " ",
                max(0, available_width - Utils.visible_width(text_with_cursor))
              )

            {[s.prompt <> text_with_cursor <> padding], s}

          [] ->
            {[s.prompt], s}
        end

      true ->
        total_width = Utils.visible_width(s.value)

        {visible_text, cursor_display} =
          if total_width < available_width do
            {s.value, s.cursor}
          else
            scroll_width =
              if s.cursor == byte_size(s.value),
                do: available_width - 1,
                else: available_width

            cursor_col = Utils.visible_width(binary_part(s.value, 0, s.cursor))

            if scroll_width > 0 do
              half_width = div(scroll_width, 2)

              start_col =
                cond do
                  cursor_col < half_width ->
                    0

                  cursor_col > total_width - half_width ->
                    max(0, total_width - scroll_width)

                  true ->
                    max(0, cursor_col - half_width)
                end

              visible_text =
                Utils.slice_by_column(s.value, start_col, scroll_width, true)

              before_cursor =
                Utils.slice_by_column(
                  s.value,
                  start_col,
                  max(0, cursor_col - start_col),
                  true
                )

              {visible_text, byte_size(before_cursor)}
            else
              {"", 0}
            end
          end

        rest =
          binary_part(
            visible_text,
            min(cursor_display, byte_size(visible_text)),
            max(0, byte_size(visible_text) - cursor_display)
          )

        {at_cursor, after_cursor} =
          case Utils.graphemes(rest) do
            [first | _] ->
              {first,
               binary_part(
                 rest,
                 byte_size(first),
                 byte_size(rest) - byte_size(first)
               )}

            [] ->
              {" ", ""}
          end

        before_cursor =
          binary_part(
            visible_text,
            0,
            min(cursor_display, byte_size(visible_text))
          )

        marker = if s.focused, do: Tui.cursor_marker(), else: ""
        cursor_char = Tui.render_fake_cursor(at_cursor)

        text_with_cursor =
          before_cursor <> marker <> cursor_char <> after_cursor

        visual_length = Utils.visible_width(text_with_cursor)

        padding =
          String.duplicate(" ", max(0, available_width - visual_length))

        {[s.prompt <> text_with_cursor <> padding], s}
    end
  end
end
