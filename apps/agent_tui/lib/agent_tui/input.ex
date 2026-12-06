defmodule AgentTui.Input do
  alias AgentTui.{Component, Keybindings, Ref, Tui, Utils, WordNavigation}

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

  def new(opts \\ []) do
    Component.new(__MODULE__, %__MODULE__{
      prompt: Keyword.get(opts, :prompt, "> "),
      placeholder: Keyword.get(opts, :placeholder, ""),
      placeholder_style: Keyword.get(opts, :placeholder_style) || fn s -> s end
    })
  end

  def get_value(component), do: Component.state(component).value

  def set_value(component, new_value) do
    Ref.update(component.ref, fn s ->
      %{s | value: new_value, cursor: min(s.cursor, byte_size(new_value))}
    end)
  end

  def set_on_submit(component, f),
    do: Ref.update(component.ref, fn s -> %{s | on_submit: f} end)

  def set_on_escape(component, f),
    do: Ref.update(component.ref, fn s -> %{s | on_escape: f} end)

  def set_focused(component, focused),
    do: Ref.update(component.ref, fn s -> %{s | focused: focused} end)

  def handle_input(component, data) do
    data =
      if Tui.find_sub(data, @paste_start, 0) do
        Ref.update(component.ref, fn s ->
          %{s | is_in_paste: true, paste_buffer: ""}
        end)

        Tui.remove_all(data, @paste_start)
      else
        data
      end

    s = Component.state(component)

    if s.is_in_paste do
      paste_buffer = s.paste_buffer <> data

      if end_index = Tui.find_sub(paste_buffer, @paste_end, 0) do
        paste_content = binary_part(paste_buffer, 0, end_index)
        handle_paste(component, paste_content)

        remaining =
          binary_part(
            paste_buffer,
            end_index + byte_size(@paste_end),
            byte_size(paste_buffer) - end_index - byte_size(@paste_end)
          )

        Ref.update(component.ref, fn st ->
          %{st | is_in_paste: false, paste_buffer: ""}
        end)

        if byte_size(remaining) > 0, do: handle_input(component, remaining)
      else
        Ref.update(component.ref, fn st ->
          %{st | paste_buffer: paste_buffer}
        end)
      end
    else
      handle_key(component, data)
    end

    :ok
  end

  defp handle_key(component, data) do
    s = Component.state(component)

    cond do
      Keybindings.matches(data, "tui.select.cancel") ->
        case s.on_escape do
          f when is_function(f) -> f.()
          nil -> :ok
        end

      Keybindings.matches(data, "tui.input.submit") or data == "\n" ->
        case s.on_submit do
          f when is_function(f) -> f.(s.value)
          nil -> :ok
        end

      Keybindings.matches(data, "tui.editor.deleteCharBackward") ->
        handle_backspace(component)

      Keybindings.matches(data, "tui.editor.deleteCharForward") ->
        handle_forward_delete(component)

      Keybindings.matches(data, "tui.editor.deleteWordBackward") ->
        delete_word_backwards(component)

      Keybindings.matches(data, "tui.editor.deleteWordForward") ->
        delete_word_forward(component)

      Keybindings.matches(data, "tui.editor.deleteToLineStart") ->
        delete_to_line_start(component)

      Keybindings.matches(data, "tui.editor.deleteToLineEnd") ->
        delete_to_line_end(component)

      Keybindings.matches(data, "tui.editor.cursorLeft") ->
        if s.cursor > 0 do
          before_cursor = binary_part(s.value, 0, s.cursor)

          case Enum.reverse(Utils.graphemes(before_cursor)) do
            [last_grapheme | _] ->
              Ref.update(component.ref, fn st ->
                %{st | cursor: st.cursor - byte_size(last_grapheme)}
              end)

            [] ->
              Ref.update(component.ref, fn st ->
                %{st | cursor: st.cursor - 1}
              end)
          end
        end

      Keybindings.matches(data, "tui.editor.cursorRight") ->
        if s.cursor < byte_size(s.value) do
          after_cursor =
            binary_part(s.value, s.cursor, byte_size(s.value) - s.cursor)

          case Utils.graphemes(after_cursor) do
            [first_grapheme | _] ->
              Ref.update(component.ref, fn st ->
                %{st | cursor: st.cursor + byte_size(first_grapheme)}
              end)

            [] ->
              Ref.update(component.ref, fn st ->
                %{st | cursor: st.cursor + 1}
              end)
          end
        end

      Keybindings.matches(data, "tui.editor.cursorLineStart") ->
        Ref.update(component.ref, fn st -> %{st | cursor: 0} end)

      Keybindings.matches(data, "tui.editor.cursorLineEnd") ->
        Ref.update(component.ref, fn st ->
          %{st | cursor: byte_size(st.value)}
        end)

      Keybindings.matches(data, "tui.editor.cursorWordLeft") ->
        move_word_backwards(component)

      Keybindings.matches(data, "tui.editor.cursorWordRight") ->
        move_word_forwards(component)

      true ->
        unless has_control_chars?(data), do: insert_character(component, data)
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

  defp insert_character(component, char) do
    Ref.update(component.ref, fn s ->
      value =
        binary_part(s.value, 0, s.cursor) <>
          char <> binary_part(s.value, s.cursor, byte_size(s.value) - s.cursor)

      %{s | value: value, cursor: s.cursor + byte_size(char)}
    end)
  end

  defp handle_backspace(component) do
    s = Component.state(component)

    if s.cursor > 0 do
      before_cursor = binary_part(s.value, 0, s.cursor)

      grapheme_length =
        case Enum.reverse(Utils.graphemes(before_cursor)) do
          [last_grapheme | _] -> byte_size(last_grapheme)
          [] -> 1
        end

      Ref.update(component.ref, fn st ->
        value =
          binary_part(st.value, 0, st.cursor - grapheme_length) <>
            binary_part(st.value, st.cursor, byte_size(st.value) - st.cursor)

        %{st | value: value, cursor: st.cursor - grapheme_length}
      end)
    end
  end

  defp handle_forward_delete(component) do
    s = Component.state(component)

    if s.cursor < byte_size(s.value) do
      after_cursor =
        binary_part(s.value, s.cursor, byte_size(s.value) - s.cursor)

      grapheme_length =
        case Utils.graphemes(after_cursor) do
          [first_grapheme | _] -> byte_size(first_grapheme)
          [] -> 1
        end

      Ref.update(component.ref, fn st ->
        value =
          binary_part(st.value, 0, st.cursor) <>
            binary_part(
              st.value,
              st.cursor + grapheme_length,
              byte_size(st.value) - st.cursor - grapheme_length
            )

        %{st | value: value}
      end)
    end
  end

  defp delete_to_line_start(component) do
    s = Component.state(component)

    if s.cursor > 0 do
      Ref.update(component.ref, fn st ->
        %{
          st
          | value:
              binary_part(st.value, st.cursor, byte_size(st.value) - st.cursor),
            cursor: 0
        }
      end)
    end
  end

  defp delete_to_line_end(component) do
    s = Component.state(component)

    if s.cursor < byte_size(s.value) do
      Ref.update(component.ref, fn st ->
        %{st | value: binary_part(st.value, 0, st.cursor)}
      end)
    end
  end

  defp delete_word_backwards(component) do
    s = Component.state(component)

    if s.cursor > 0 do
      old_cursor = s.cursor
      move_word_backwards(component)
      delete_from = Component.state(component).cursor

      Ref.update(component.ref, fn st ->
        value =
          binary_part(st.value, 0, delete_from) <>
            binary_part(st.value, old_cursor, byte_size(st.value) - old_cursor)

        %{st | value: value, cursor: delete_from}
      end)
    end
  end

  defp delete_word_forward(component) do
    s = Component.state(component)

    if s.cursor < byte_size(s.value) do
      old_cursor = s.cursor
      move_word_forwards(component)
      delete_to = Component.state(component).cursor

      Ref.update(component.ref, fn st ->
        value =
          binary_part(st.value, 0, old_cursor) <>
            binary_part(st.value, delete_to, byte_size(st.value) - delete_to)

        %{st | value: value}
      end)
    end
  end

  defp move_word_backwards(component) do
    s = Component.state(component)

    if s.cursor > 0 do
      Ref.update(component.ref, fn st ->
        %{st | cursor: WordNavigation.find_word_backward(st.value, st.cursor)}
      end)
    end
  end

  defp move_word_forwards(component) do
    s = Component.state(component)

    if s.cursor < byte_size(s.value) do
      Ref.update(component.ref, fn st ->
        %{st | cursor: WordNavigation.find_word_forward(st.value, st.cursor)}
      end)
    end
  end

  defp handle_paste(component, pasted_text) do
    clean_text = String.replace(pasted_text, ["\r", "\n", "\t"], "    ")

    Ref.update(component.ref, fn s ->
      value =
        binary_part(s.value, 0, s.cursor) <>
          clean_text <>
          binary_part(s.value, s.cursor, byte_size(s.value) - s.cursor)

      %{s | value: value, cursor: s.cursor + byte_size(clean_text)}
    end)
  end

  def render(component, width) do
    s = Component.state(component)
    available_width = width - Utils.visible_width(s.prompt)

    cond do
      available_width <= 0 ->
        [Utils.truncate_to_width(s.prompt, width, ellipsis: "")]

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

            [s.prompt <> text_with_cursor <> padding]

          [] ->
            [s.prompt]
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

        [s.prompt <> text_with_cursor <> padding]
    end
  end
end
