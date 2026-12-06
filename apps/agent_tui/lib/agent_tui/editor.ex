defmodule AgentTui.Editor do
  alias AgentTui.{Component, Keybindings, Keys, Ref, Tui, Utils, WordNavigation}

  defmodule TextChunk do
    @enforce_keys [:tc_text, :tc_start_index, :tc_end_index]
    defstruct [:tc_text, :tc_start_index, :tc_end_index]
  end

  defmodule LayoutLine do
    @enforce_keys [:ll_text, :ll_has_cursor, :ll_cursor_pos]
    defstruct [:ll_text, :ll_has_cursor, :ll_cursor_pos]
  end

  defmodule VisualLine do
    @enforce_keys [:vl_logical_line, :vl_start_col, :vl_length]
    defstruct [:vl_logical_line, :vl_start_col, :vl_length]
  end

  defmodule EditorTheme do
    @enforce_keys [:et_border_color]
    defstruct [:et_border_color]
  end

  defstruct tui: nil,
            theme: nil,
            es_lines: [""],
            es_cursor_line: 0,
            es_cursor_col: 0,
            placeholder: "",
            focused: false,
            padding_x: 0,
            show_borders: true,
            last_width: 80,
            rendered_visible_line_count: 1,
            scroll_offset: 0,
            paste_buffer: "",
            is_in_paste: false,
            jump_mode: nil,
            preferred_visual_col: nil,
            snapped_from_cursor_col: nil,
            on_submit: nil,
            on_change: nil,
            disable_submit: false

  @paste_start "\e[200~"
  @paste_end "\e[201~"

  def new(tui, %EditorTheme{} = theme, opts \\ []) do
    Component.new(__MODULE__, %__MODULE__{
      tui: tui,
      theme: theme,
      padding_x: Keyword.get(opts, :padding_x, 0),
      show_borders: Keyword.get(opts, :show_borders, true),
      placeholder: Keyword.get(opts, :placeholder, "")
    })
  end

  def get_padding_x(component), do: Component.state(component).padding_x

  def set_padding_x(component, padding) do
    new_padding = max(0, padding)
    s = Component.state(component)

    if s.padding_x != new_padding do
      Ref.update(component.ref, fn st -> %{st | padding_x: new_padding} end)
      Tui.request_render(s.tui)
    end
  end

  def set_on_submit(component, f),
    do: Ref.update(component.ref, fn s -> %{s | on_submit: f} end)

  def set_on_change(component, f),
    do: Ref.update(component.ref, fn s -> %{s | on_change: f} end)

  def set_disable_submit(component, disabled) do
    Ref.update(component.ref, fn s -> %{s | disable_submit: disabled} end)
  end

  def set_focused(component, focused) do
    Ref.update(component.ref, fn s -> %{s | focused: focused} end)
  end

  def get_text(component) do
    Component.state(component).es_lines |> Enum.join("\n")
  end

  def set_text(component, text) do
    normalized = normalize_text(text)
    set_text_internal(component, normalized)
  end

  def insert_text_at_cursor(component, text) do
    if byte_size(text) > 0, do: insert_text_at_cursor_internal(component, text)
  end

  def indexed_graphemes(line) do
    line
    |> Utils.graphemes()
    |> indexed_graphemes(0, [])
  end

  defp indexed_graphemes([], _pos, acc), do: Enum.reverse(acc)

  defp indexed_graphemes([g | rest], pos, acc) do
    indexed_graphemes(rest, pos + byte_size(g), [{pos, g} | acc])
  end

  def word_wrap_line(line, max_width) do
    if line == "" or max_width <= 0 do
      [%TextChunk{tc_text: "", tc_start_index: 0, tc_end_index: 0}]
    else
      line_width = Utils.visible_width(line)

      if line_width <= max_width do
        [
          %TextChunk{
            tc_text: line,
            tc_start_index: 0,
            tc_end_index: byte_size(line)
          }
        ]
      else
        segments = indexed_graphemes(line)
        wrap_loop(segments, line, max_width, [], 0, 0, -1, 0)
      end
    end
  end

  defp wrap_loop(
         [],
         line,
         _max_width,
         chunks,
         chunk_start,
         _current_width,
         _wrap_opp,
         _opp_w
       ) do
    chunk = %TextChunk{
      tc_text: binary_part(line, chunk_start, byte_size(line) - chunk_start),
      tc_start_index: chunk_start,
      tc_end_index: byte_size(line)
    }

    Enum.reverse([chunk | chunks])
  end

  defp wrap_loop(
         [{char_index, grapheme} | rest],
         line,
         max_width,
         chunks,
         chunk_start,
         current_width,
         wrap_opp_index,
         wrap_opp_width
       ) do
    g_width = Utils.visible_width(grapheme)
    is_ws = Utils.is_whitespace_char(grapheme)

    {chunks, chunk_start, current_width, wrap_opp_index} =
      if current_width + g_width > max_width do
        if wrap_opp_index >= 0 and
             current_width - wrap_opp_width + g_width <= max_width do
          chunk = %TextChunk{
            tc_text:
              binary_part(line, chunk_start, wrap_opp_index - chunk_start),
            tc_start_index: chunk_start,
            tc_end_index: wrap_opp_index
          }

          {[chunk | chunks], wrap_opp_index, current_width - wrap_opp_width, -1}
        else
          if chunk_start < char_index do
            chunk = %TextChunk{
              tc_text: binary_part(line, chunk_start, char_index - chunk_start),
              tc_start_index: chunk_start,
              tc_end_index: char_index
            }

            {[chunk | chunks], char_index, 0, -1}
          else
            {chunks, chunk_start, current_width, -1}
          end
        end
      else
        {chunks, chunk_start, current_width, wrap_opp_index}
      end

    current_width = current_width + g_width

    {wrap_opp_index, wrap_opp_width} =
      case rest do
        [{next_index, next_grapheme} | _] ->
          cond do
            is_ws and not Utils.is_whitespace_char(next_grapheme) ->
              {next_index, current_width}

            not is_ws and not Utils.is_whitespace_char(next_grapheme) ->
              is_cjk = Utils.cjk_break(grapheme)
              next_is_cjk = Utils.cjk_break(next_grapheme)

              if is_cjk or next_is_cjk,
                do: {next_index, current_width},
                else: {wrap_opp_index, wrap_opp_width}

            true ->
              {wrap_opp_index, wrap_opp_width}
          end

        [] ->
          {wrap_opp_index, wrap_opp_width}
      end

    wrap_loop(
      rest,
      line,
      max_width,
      chunks,
      chunk_start,
      current_width,
      wrap_opp_index,
      wrap_opp_width
    )
  end

  def create_scroll_border(direction, hidden_line_count, width) do
    available_width = max(0, width)
    label = " #{direction} #{hidden_line_count} more "
    label_width = Utils.visible_width(label)

    if label_width + 2 <= available_width do
      left_width = div(available_width - label_width, 2)

      Tui.repeat("─", left_width) <>
        label <>
        Tui.repeat("─", available_width - left_width - label_width)
    else
      indicator = "─── #{direction} #{hidden_line_count} more "
      remaining = available_width - Utils.visible_width(indicator)

      if remaining >= 0 do
        indicator <> Tui.repeat("─", remaining)
      else
        ellipsis = binary_part("...", 0, min(3, available_width))
        indicator_width = available_width - Utils.visible_width(ellipsis)

        Utils.slice_by_column(indicator, 0, indicator_width, true) <>
          ellipsis
      end
    end
  end

  def handle_input(component, data) do
    case handle_jump_mode(component, data) do
      :handled -> :ok
      :cont -> handle_input_main(component, data)
    end
  end

  defp handle_jump_mode(component, data) do
    s = Component.state(component)

    case s.jump_mode do
      nil ->
        :cont

      direction ->
        if Keybindings.matches(data, "tui.editor.jumpForward") or
             Keybindings.matches(data, "tui.editor.jumpBackward") do
          Ref.update(component.ref, fn st -> %{st | jump_mode: nil} end)
          :handled
        else
          printable =
            case Keys.decode_printable_key(data) do
              nil ->
                if byte_size(data) > 0 and :binary.at(data, 0) >= 32,
                  do: data,
                  else: nil

              p ->
                p
            end

          case printable do
            nil ->
              Ref.update(component.ref, fn st -> %{st | jump_mode: nil} end)
              :cont

            p ->
              jump_to_char(component, p, direction)
              :handled
          end
        end
    end
  end

  defp handle_input_main(component, data) do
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

        if byte_size(paste_content) > 0,
          do: handle_paste(component, paste_content)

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
      handle_input_dispatch(component, data)
    end

    :ok
  end

  defp handle_input_dispatch(component, data) do
    s = Component.state(component)

    cond do
      Keybindings.matches(data, "tui.input.copy") ->
        :ok

      Keybindings.matches(data, "tui.editor.deleteToLineEnd") ->
        delete_to_end_of_line(component)

      Keybindings.matches(data, "tui.editor.deleteToLineStart") ->
        delete_to_start_of_line(component)

      Keybindings.matches(data, "tui.editor.deleteWordBackward") ->
        delete_word_backwards(component)

      Keybindings.matches(data, "tui.editor.deleteWordForward") ->
        delete_word_forward(component)

      Keybindings.matches(data, "tui.editor.deleteCharBackward") or
          Keys.matches_key(data, "shift+backspace") ->
        handle_backspace(component)

      Keybindings.matches(data, "tui.editor.deleteCharForward") or
          Keys.matches_key(data, "shift+delete") ->
        handle_forward_delete(component)

      Keybindings.matches(data, "tui.editor.cursorLineStart") ->
        move_to_line_start(component)

      Keybindings.matches(data, "tui.editor.cursorLineEnd") ->
        move_to_line_end(component)

      Keybindings.matches(data, "tui.editor.cursorWordLeft") ->
        move_word_backwards(component)

      Keybindings.matches(data, "tui.editor.cursorWordRight") ->
        move_word_forwards(component)

      is_new_line_input(data) ->
        add_new_line(component)

      Keybindings.matches(data, "tui.input.submit") ->
        unless s.disable_submit do
          current_line = get_line(s, s.es_cursor_line)

          if s.es_cursor_col > 0 and
               :binary.at(current_line, s.es_cursor_col - 1) == ?\\ do
            handle_backspace(component)
            add_new_line(component)
          else
            submit_value(component)
          end
        end

      Keybindings.matches(data, "tui.editor.cursorUp") ->
        if is_on_first_visual_line(component) do
          unless is_editor_empty(s) or s.es_cursor_col == 0,
            do: move_to_line_start(component)
        else
          move_cursor(component, -1, 0)
        end

      Keybindings.matches(data, "tui.editor.cursorDown") ->
        if is_on_last_visual_line(component) do
          move_to_line_end(component)
        else
          move_cursor(component, 1, 0)
        end

      Keybindings.matches(data, "tui.editor.cursorRight") ->
        move_cursor(component, 0, 1)

      Keybindings.matches(data, "tui.editor.cursorLeft") ->
        move_cursor(component, 0, -1)

      Keybindings.matches(data, "tui.editor.pageUp") ->
        page_scroll(component, -1)

      Keybindings.matches(data, "tui.editor.pageDown") ->
        page_scroll(component, 1)

      Keybindings.matches(data, "tui.editor.jumpForward") ->
        Ref.update(component.ref, fn st -> %{st | jump_mode: :forward} end)

      Keybindings.matches(data, "tui.editor.jumpBackward") ->
        Ref.update(component.ref, fn st -> %{st | jump_mode: :backward} end)

      Keys.matches_key(data, "shift+space") ->
        insert_character(component, " ")

      true ->
        case Keys.decode_printable_key(data) do
          nil ->
            if byte_size(data) > 0 and :binary.at(data, 0) >= 32,
              do: insert_character(component, data)

          printable ->
            insert_character(component, printable)
        end
    end

    :ok
  end

  defp is_new_line_input(data) do
    Keybindings.matches(data, "tui.input.newLine") or
      (byte_size(data) > 1 and :binary.at(data, 0) == 10) or
      data == "\e\r" or
      data == "\e[13;2~" or
      (byte_size(data) > 1 and String.contains?(data, "\e") and
         String.contains?(data, "\r")) or
      data == "\n"
  end

  defp get_line(s, i) do
    if i >= 0 and i < length(s.es_lines), do: Enum.at(s.es_lines, i), else: ""
  end

  defp notify_change(component) do
    s = Component.state(component)

    case s.on_change do
      f when is_function(f) -> f.(get_text(component))
      nil -> :ok
    end
  end

  defp is_editor_empty(s), do: length(s.es_lines) == 1 and hd(s.es_lines) == ""

  defp insert_character(component, char) do
    Ref.update(component.ref, fn s ->
      line = get_line(s, s.es_cursor_line)
      before = binary_part(line, 0, s.es_cursor_col)

      after_part =
        binary_part(line, s.es_cursor_col, byte_size(line) - s.es_cursor_col)

      lines =
        List.replace_at(
          s.es_lines,
          s.es_cursor_line,
          before <> char <> after_part
        )

      s = %{s | es_lines: lines}
      set_cursor_col(s, s.es_cursor_col + byte_size(char))
    end)

    notify_change(component)
  end

  defp handle_paste(component, pasted_text) do
    clean_text = normalize_text(pasted_text)

    filtered_text =
      clean_text
      |> Utils.graphemes()
      |> Enum.filter(fn g ->
        byte_size(g) > 0 and (:binary.at(g, 0) == ?\n or :binary.at(g, 0) >= 32)
      end)
      |> IO.iodata_to_binary()

    s = Component.state(component)

    filtered_text =
      if byte_size(filtered_text) > 0 and
           :binary.at(filtered_text, 0) in [?/, ?~, ?.] do
        current_line = get_line(s, s.es_cursor_line)

        char_before_cursor =
          if s.es_cursor_col > 0,
            do: :binary.at(current_line, s.es_cursor_col - 1),
            else: nil

        case char_before_cursor do
          c
          when not is_nil(c) and
                 ((?a <= c and c <= ?z) or (?A <= c and c <= ?Z) or
                    (?0 <= c and c <= ?9)) ->
            " " <> filtered_text

          _ ->
            filtered_text
        end
      else
        filtered_text
      end

    insert_text_at_cursor_internal(component, filtered_text)
  end

  defp add_new_line(component) do
    Ref.update(component.ref, fn s ->
      current_line = get_line(s, s.es_cursor_line)
      before = binary_part(current_line, 0, s.es_cursor_col)

      after_part =
        binary_part(
          current_line,
          s.es_cursor_col,
          byte_size(current_line) - s.es_cursor_col
        )

      lines =
        List.replace_at(
          s.es_lines,
          s.es_cursor_line,
          before
        )

      lines = List.insert_at(lines, s.es_cursor_line + 1, after_part)
      s = %{s | es_lines: lines, es_cursor_line: s.es_cursor_line + 1}
      set_cursor_col(s, 0)
    end)

    notify_change(component)
  end

  defp submit_value(component) do
    result = get_text(component) |> String.trim()

    Ref.update(component.ref, fn s ->
      %{
        s
        | es_lines: [""],
          es_cursor_line: 0,
          es_cursor_col: 0,
          scroll_offset: 0
      }
    end)

    notify_change(component)

    case Component.state(component).on_submit do
      f when is_function(f) -> f.(result)
      nil -> :ok
    end
  end

  defp handle_backspace(component) do
    Ref.update(component.ref, fn s ->
      if s.es_cursor_col > 0 do
        line = get_line(s, s.es_cursor_line)
        before_cursor = binary_part(line, 0, s.es_cursor_col)

        grapheme_length =
          case Enum.reverse(Utils.graphemes(before_cursor)) do
            [last_grapheme | _] -> byte_size(last_grapheme)
            [] -> 1
          end

        before = binary_part(line, 0, s.es_cursor_col - grapheme_length)

        after_part =
          binary_part(line, s.es_cursor_col, byte_size(line) - s.es_cursor_col)

        lines =
          List.replace_at(s.es_lines, s.es_cursor_line, before <> after_part)

        set_cursor_col(
          %{s | es_lines: lines},
          s.es_cursor_col - grapheme_length
        )
      else
        if s.es_cursor_line > 0 do
          current_line = get_line(s, s.es_cursor_line)
          previous_line = get_line(s, s.es_cursor_line - 1)

          lines =
            s.es_lines
            |> List.replace_at(
              s.es_cursor_line - 1,
              previous_line <> current_line
            )
            |> List.delete_at(s.es_cursor_line)

          s = %{s | es_lines: lines, es_cursor_line: s.es_cursor_line - 1}
          set_cursor_col(s, byte_size(previous_line))
        else
          s
        end
      end
    end)

    notify_change(component)
  end

  defp handle_forward_delete(component) do
    Ref.update(component.ref, fn s ->
      current_line = get_line(s, s.es_cursor_line)

      if s.es_cursor_col < byte_size(current_line) do
        after_cursor =
          binary_part(
            current_line,
            s.es_cursor_col,
            byte_size(current_line) - s.es_cursor_col
          )

        grapheme_length =
          case Utils.graphemes(after_cursor) do
            [first_grapheme | _] -> byte_size(first_grapheme)
            [] -> 1
          end

        before = binary_part(current_line, 0, s.es_cursor_col)

        after_part =
          binary_part(
            current_line,
            s.es_cursor_col + grapheme_length,
            byte_size(current_line) - s.es_cursor_col - grapheme_length
          )

        %{
          s
          | es_lines:
              List.replace_at(
                s.es_lines,
                s.es_cursor_line,
                before <> after_part
              )
        }
      else
        if s.es_cursor_line < length(s.es_lines) - 1 do
          next_line = get_line(s, s.es_cursor_line + 1)

          lines =
            s.es_lines
            |> List.replace_at(s.es_cursor_line, current_line <> next_line)
            |> List.delete_at(s.es_cursor_line + 1)

          %{s | es_lines: lines}
        else
          s
        end
      end
    end)

    notify_change(component)
  end

  defp set_cursor_col(s, col) do
    %{
      s
      | es_cursor_col: col,
        preferred_visual_col: nil,
        snapped_from_cursor_col: nil
    }
  end

  defp move_to_line_start(component) do
    Ref.update(component.ref, fn s -> set_cursor_col(s, 0) end)
  end

  defp move_to_line_end(component) do
    Ref.update(component.ref, fn s ->
      set_cursor_col(s, byte_size(get_line(s, s.es_cursor_line)))
    end)
  end

  defp delete_to_start_of_line(component) do
    Ref.update(component.ref, fn s ->
      current_line = get_line(s, s.es_cursor_line)

      if s.es_cursor_col > 0 do
        lines =
          List.replace_at(
            s.es_lines,
            s.es_cursor_line,
            binary_part(
              current_line,
              s.es_cursor_col,
              byte_size(current_line) - s.es_cursor_col
            )
          )

        set_cursor_col(%{s | es_lines: lines}, 0)
      else
        if s.es_cursor_line > 0 do
          previous_line = get_line(s, s.es_cursor_line - 1)

          lines =
            s.es_lines
            |> List.replace_at(
              s.es_cursor_line - 1,
              previous_line <> current_line
            )
            |> List.delete_at(s.es_cursor_line)

          s = %{s | es_lines: lines, es_cursor_line: s.es_cursor_line - 1}
          set_cursor_col(s, byte_size(previous_line))
        else
          s
        end
      end
    end)

    notify_change(component)
  end

  defp delete_to_end_of_line(component) do
    Ref.update(component.ref, fn s ->
      current_line = get_line(s, s.es_cursor_line)

      if s.es_cursor_col < byte_size(current_line) do
        lines =
          List.replace_at(
            s.es_lines,
            s.es_cursor_line,
            binary_part(current_line, 0, s.es_cursor_col)
          )

        %{s | es_lines: lines}
      else
        if s.es_cursor_line < length(s.es_lines) - 1 do
          next_line = get_line(s, s.es_cursor_line + 1)

          lines =
            s.es_lines
            |> List.replace_at(s.es_cursor_line, current_line <> next_line)
            |> List.delete_at(s.es_cursor_line + 1)

          %{s | es_lines: lines}
        else
          s
        end
      end
    end)

    notify_change(component)
  end

  defp delete_word_backwards(component) do
    s = Component.state(component)

    if s.es_cursor_col == 0 do
      if s.es_cursor_line > 0 do
        Ref.update(component.ref, fn st ->
          current_line = get_line(st, st.es_cursor_line)
          previous_line = get_line(st, st.es_cursor_line - 1)

          lines =
            st.es_lines
            |> List.replace_at(
              st.es_cursor_line - 1,
              previous_line <> current_line
            )
            |> List.delete_at(st.es_cursor_line)

          st = %{st | es_lines: lines, es_cursor_line: st.es_cursor_line - 1}
          set_cursor_col(st, byte_size(previous_line))
        end)

        notify_change(component)
      end
    else
      move_word_backwards(component)
      delete_from = Component.state(component).es_cursor_col

      Ref.update(component.ref, fn st ->
        current_line = get_line(st, st.es_cursor_line)

        lines =
          List.replace_at(
            st.es_lines,
            st.es_cursor_line,
            binary_part(current_line, 0, delete_from) <>
              binary_part(
                current_line,
                st.es_cursor_col,
                byte_size(current_line) - st.es_cursor_col
              )
          )

        set_cursor_col(%{st | es_lines: lines}, delete_from)
      end)

      notify_change(component)
    end
  end

  defp delete_word_forward(component) do
    s = Component.state(component)
    current_line = get_line(s, s.es_cursor_line)

    if s.es_cursor_col >= byte_size(current_line) do
      if s.es_cursor_line < length(s.es_lines) - 1 do
        Ref.update(component.ref, fn st ->
          current_line = get_line(st, st.es_cursor_line)
          next_line = get_line(st, st.es_cursor_line + 1)

          lines =
            st.es_lines
            |> List.replace_at(st.es_cursor_line, current_line <> next_line)
            |> List.delete_at(st.es_cursor_line + 1)

          %{st | es_lines: lines}
        end)

        notify_change(component)
      end
    else
      move_word_forwards(component)
      delete_to = Component.state(component).es_cursor_col

      Ref.update(component.ref, fn st ->
        current_line = get_line(st, st.es_cursor_line)

        lines =
          List.replace_at(
            st.es_lines,
            st.es_cursor_line,
            binary_part(current_line, 0, st.es_cursor_col) <>
              binary_part(
                current_line,
                delete_to,
                byte_size(current_line) - delete_to
              )
          )

        %{st | es_lines: lines}
      end)

      notify_change(component)
    end
  end

  defp move_word_backwards(component) do
    Ref.update(component.ref, fn s ->
      current_line = get_line(s, s.es_cursor_line)

      if s.es_cursor_col == 0 do
        if s.es_cursor_line > 0 do
          s = %{s | es_cursor_line: s.es_cursor_line - 1}
          set_cursor_col(s, byte_size(get_line(s, s.es_cursor_line)))
        else
          s
        end
      else
        set_cursor_col(
          s,
          WordNavigation.find_word_backward(current_line, s.es_cursor_col)
        )
      end
    end)
  end

  defp move_word_forwards(component) do
    Ref.update(component.ref, fn s ->
      current_line = get_line(s, s.es_cursor_line)

      if s.es_cursor_col >= byte_size(current_line) do
        if s.es_cursor_line < length(s.es_lines) - 1 do
          s = %{s | es_cursor_line: s.es_cursor_line + 1}
          set_cursor_col(s, 0)
        else
          s
        end
      else
        set_cursor_col(
          s,
          WordNavigation.find_word_forward(current_line, s.es_cursor_col)
        )
      end
    end)
  end

  defp move_to_visual_line(
         component,
         visual_lines,
         current_visual_line,
         target_visual_line
       ) do
    Ref.update(component.ref, fn s ->
      do_move_to_visual_line(
        s,
        visual_lines,
        current_visual_line,
        target_visual_line
      )
    end)
  end

  defp do_move_to_visual_line(
         s,
         visual_lines,
         current_visual_line,
         target_visual_line
       ) do
    current_vl = Enum.at(visual_lines, current_visual_line)
    target_vl = Enum.at(visual_lines, target_visual_line)

    current_visual_col =
      case s.snapped_from_cursor_col do
        nil ->
          s.es_cursor_col - current_vl.vl_start_col

        snapped_col ->
          vl_index =
            find_visual_line_at(
              visual_lines,
              current_vl.vl_logical_line,
              snapped_col
            )

          snapped_col - Enum.at(visual_lines, vl_index).vl_start_col
      end

    is_last_source_segment =
      current_visual_line == length(visual_lines) - 1 or
        Enum.at(visual_lines, current_visual_line + 1).vl_logical_line !=
          current_vl.vl_logical_line

    source_max_visual_col =
      if is_last_source_segment,
        do: current_vl.vl_length,
        else: max(0, current_vl.vl_length - 1)

    is_last_target_segment =
      target_visual_line == length(visual_lines) - 1 or
        Enum.at(visual_lines, target_visual_line + 1).vl_logical_line !=
          target_vl.vl_logical_line

    target_max_visual_col =
      if is_last_target_segment,
        do: target_vl.vl_length,
        else: max(0, target_vl.vl_length - 1)

    {move_to_visual_col, s} =
      compute_vertical_move_column(
        s,
        current_visual_col,
        source_max_visual_col,
        target_max_visual_col
      )

    s = %{s | es_cursor_line: target_vl.vl_logical_line}
    target_col = target_vl.vl_start_col + move_to_visual_col
    logical_line = get_line(s, target_vl.vl_logical_line)
    s = %{s | es_cursor_col: min(target_col, byte_size(logical_line))}

    segments = indexed_graphemes(logical_line)

    {s, continued} =
      iterate_move_segments(
        s,
        visual_lines,
        current_visual_line,
        target_visual_line,
        segments,
        target_vl
      )

    if continued and
         Enum.all?(segments, fn {seg_index, seg} ->
           byte_size(seg) <= 1 or s.es_cursor_col >= seg_index + byte_size(seg) or
             seg_index > s.es_cursor_col
         end) do
      %{s | snapped_from_cursor_col: nil}
    else
      s
    end
  end

  defp iterate_move_segments(s, _vls, _cur, _tgt, [], _target_vl), do: {s, true}

  defp iterate_move_segments(
         s,
         vls,
         cur,
         tgt,
         [{seg_index, seg} | rest],
         target_vl
       ) do
    cond do
      seg_index > s.es_cursor_col ->
        {s, true}

      byte_size(seg) <= 1 ->
        iterate_move_segments(s, vls, cur, tgt, rest, target_vl)

      s.es_cursor_col < seg_index + byte_size(seg) ->
        is_continuation = seg_index < target_vl.vl_start_col
        is_moving_down = tgt > cur

        if is_continuation and is_moving_down do
          seg_end = seg_index + byte_size(seg)

          next =
            advance_while(
              tgt + 1,
              length(vls),
              fn i ->
                vl = Enum.at(vls, i)

                vl.vl_logical_line == target_vl.vl_logical_line and
                  vl.vl_start_col < seg_end
              end
            )

          if next < length(vls) do
            {do_move_to_visual_line(s, vls, cur, next), false}
          else
            iterate_move_segments(s, vls, cur, tgt, rest, target_vl)
          end
        else
          s = %{
            s
            | snapped_from_cursor_col: s.es_cursor_col,
              es_cursor_col: seg_index
          }

          {s, false}
        end

      true ->
        iterate_move_segments(s, vls, cur, tgt, rest, target_vl)
    end
  end

  defp advance_while(i, max, pred) do
    if i < max and pred.(i), do: advance_while(i + 1, max, pred), else: i
  end

  defp compute_vertical_move_column(
         s,
         current_visual_col,
         source_max_visual_col,
         target_max_visual_col
       ) do
    has_preferred = not is_nil(s.preferred_visual_col)
    cursor_in_middle = current_visual_col < source_max_visual_col
    target_too_short = target_max_visual_col < current_visual_col

    if not has_preferred or cursor_in_middle do
      if target_too_short do
        {target_max_visual_col, %{s | preferred_visual_col: current_visual_col}}
      else
        {current_visual_col, %{s | preferred_visual_col: nil}}
      end
    else
      preferred = s.preferred_visual_col
      target_cant_fit_preferred = target_max_visual_col < preferred

      if target_too_short or target_cant_fit_preferred do
        {target_max_visual_col, s}
      else
        {preferred, %{s | preferred_visual_col: nil}}
      end
    end
  end

  defp build_visual_line_map(s, width) do
    s.es_lines
    |> Enum.with_index()
    |> Enum.reduce([], fn {line, i}, acc ->
      line_vis_width = Utils.visible_width(line)

      cond do
        line == "" ->
          [%VisualLine{vl_logical_line: i, vl_start_col: 0, vl_length: 0} | acc]

        line_vis_width <= width ->
          [
            %VisualLine{
              vl_logical_line: i,
              vl_start_col: 0,
              vl_length: byte_size(line)
            }
            | acc
          ]

        true ->
          chunks = word_wrap_line(line, width)

          Enum.reduce(chunks, acc, fn chunk, acc ->
            [
              %VisualLine{
                vl_logical_line: i,
                vl_start_col: chunk.tc_start_index,
                vl_length: chunk.tc_end_index - chunk.tc_start_index
              }
              | acc
            ]
          end)
      end
    end)
    |> Enum.reverse()
  end

  defp find_visual_line_at(visual_lines, line, col) do
    result = length(visual_lines) - 1

    visual_lines
    |> Enum.with_index()
    |> Enum.reduce_while(result, fn {vl, i}, result ->
      if vl.vl_logical_line == line do
        offset = col - vl.vl_start_col

        is_last_segment_of_line =
          i == length(visual_lines) - 1 or
            Enum.at(visual_lines, i + 1).vl_logical_line != vl.vl_logical_line

        if offset >= 0 and
             (offset < vl.vl_length or
                (is_last_segment_of_line and offset == vl.vl_length)) do
          {:halt, i}
        else
          {:cont, result}
        end
      else
        {:cont, result}
      end
    end)
  end

  defp find_current_visual_line(s, visual_lines) do
    find_visual_line_at(visual_lines, s.es_cursor_line, s.es_cursor_col)
  end

  defp move_cursor(component, delta_line, delta_col) do
    s0 = Component.state(component)
    visual_lines = build_visual_line_map(s0, s0.last_width)
    current_visual_line = find_current_visual_line(s0, visual_lines)

    if delta_line != 0 do
      target_visual_line = current_visual_line + delta_line

      if target_visual_line >= 0 and target_visual_line < length(visual_lines) do
        move_to_visual_line(
          component,
          visual_lines,
          current_visual_line,
          target_visual_line
        )
      end
    end

    if delta_col != 0 do
      s = Component.state(component)

      current_line = get_line(s, s.es_cursor_line)

      if delta_col > 0 do
        cond do
          s.es_cursor_col < byte_size(current_line) ->
            after_cursor =
              binary_part(
                current_line,
                s.es_cursor_col,
                byte_size(current_line) - s.es_cursor_col
              )

            grapheme_length =
              case Utils.graphemes(after_cursor) do
                [first_grapheme | _] -> byte_size(first_grapheme)
                [] -> 1
              end

            set_cursor_col_update(component, s.es_cursor_col + grapheme_length)

          s.es_cursor_line < length(s.es_lines) - 1 ->
            Ref.update(component.ref, fn st ->
              st = %{st | es_cursor_line: st.es_cursor_line + 1}
              set_cursor_col(st, 0)
            end)

          true ->
            Ref.update(component.ref, fn st ->
              cvl = Enum.at(visual_lines, current_visual_line)

              %{st | preferred_visual_col: st.es_cursor_col - cvl.vl_start_col}
            end)
        end
      else
        cond do
          s.es_cursor_col > 0 ->
            before_cursor = binary_part(current_line, 0, s.es_cursor_col)

            grapheme_length =
              case Enum.reverse(Utils.graphemes(before_cursor)) do
                [last_grapheme | _] -> byte_size(last_grapheme)
                [] -> 1
              end

            set_cursor_col_update(component, s.es_cursor_col - grapheme_length)

          s.es_cursor_line > 0 ->
            Ref.update(component.ref, fn st ->
              st = %{st | es_cursor_line: st.es_cursor_line - 1}
              set_cursor_col(st, byte_size(get_line(st, st.es_cursor_line)))
            end)

          true ->
            :ok
        end
      end
    end
  end

  defp set_cursor_col_update(component, col) do
    Ref.update(component.ref, fn s -> set_cursor_col(s, col) end)
  end

  defp page_scroll(component, direction) do
    s = Component.state(component)
    terminal_rows = s.tui |> Tui.terminal() |> terminal_rows()
    page_size = max(5, div(terminal_rows * 3, 10))
    visual_lines = build_visual_line_map(s, s.last_width)
    current_visual_line = find_current_visual_line(s, visual_lines)

    target_visual_line =
      max(
        0,
        min(
          length(visual_lines) - 1,
          current_visual_line + direction * page_size
        )
      )

    move_to_visual_line(
      component,
      visual_lines,
      current_visual_line,
      target_visual_line
    )
  end

  defp terminal_rows(terminal), do: AgentTui.Terminal.rows(terminal)

  defp jump_to_char(component, char, direction) do
    is_forward = direction == :forward
    c = :binary.at(char, 0)
    s = Component.state(component)
    line_count = length(s.es_lines)
    end_index = if is_forward, do: line_count, else: -1
    step = if is_forward, do: 1, else: -1

    jump_loop(component, s, c, is_forward, end_index, step, s.es_cursor_line)
  end

  defp jump_loop(_component, _s, _c, _is_forward, end_index, _step, line_idx)
       when line_idx == end_index,
       do: :ok

  defp jump_loop(component, s, c, is_forward, end_index, step, line_idx) do
    line = get_line(s, line_idx)
    is_current_line = line_idx == s.es_cursor_line

    search_from =
      if is_current_line do
        if is_forward, do: s.es_cursor_col + 1, else: s.es_cursor_col - 1
      else
        if is_forward, do: 0, else: byte_size(line) - 1
      end

    idx =
      if is_forward do
        index_of_char_from(line, c, search_from)
      else
        if search_from < 0,
          do: nil,
          else: last_index_of_char_before(line, c, search_from)
      end

    case idx do
      nil ->
        jump_loop(component, s, c, is_forward, end_index, step, line_idx + step)

      i ->
        Ref.update(component.ref, fn st ->
          st = %{st | es_cursor_line: line_idx}
          set_cursor_col(st, i)
        end)

        :ok
    end
  end

  defp index_of_char_from(s, c, from) do
    n = byte_size(s)
    from = max(0, from)

    if from >= n do
      nil
    else
      case :binary.at(s, from) do
        ^c -> from
        _ -> index_of_char_from(s, c, from + 1)
      end
    end
  end

  defp last_index_of_char_before(s, c, before) do
    start = min(byte_size(s) - 1, before)

    last_loop(s, c, start)
  end

  defp last_loop(_s, _c, i) when i < 0, do: nil

  defp last_loop(s, c, i) do
    case :binary.at(s, i) do
      ^c -> i
      _ -> last_loop(s, c, i - 1)
    end
  end

  defp is_on_first_visual_line(component) do
    s = Component.state(component)
    visual_lines = build_visual_line_map(s, s.last_width)
    find_current_visual_line(s, visual_lines) == 0
  end

  defp is_on_last_visual_line(component) do
    s = Component.state(component)
    visual_lines = build_visual_line_map(s, s.last_width)
    find_current_visual_line(s, visual_lines) == length(visual_lines) - 1
  end

  defp normalize_text(text) do
    text
    |> String.replace(["\r", "\n"], "\n")
    |> String.replace("\t", "    ")
  end

  defp insert_text_at_cursor_internal(component, text) do
    if byte_size(text) > 0 do
      Ref.update(component.ref, fn s ->
        normalized = normalize_text(text)
        inserted_lines = String.split(normalized, "\n")
        current_line = get_line(s, s.es_cursor_line)
        before_cursor = binary_part(current_line, 0, s.es_cursor_col)

        after_cursor =
          binary_part(
            current_line,
            s.es_cursor_col,
            byte_size(current_line) - s.es_cursor_col
          )

        if length(inserted_lines) == 1 do
          lines =
            List.replace_at(
              s.es_lines,
              s.es_cursor_line,
              before_cursor <> normalized <> after_cursor
            )

          set_cursor_col(
            %{s | es_lines: lines},
            s.es_cursor_col + byte_size(normalized)
          )
        else
          first_inserted = hd(inserted_lines)
          last_inserted = List.last(inserted_lines)

          middle_inserted =
            inserted_lines |> Enum.slice(1, length(inserted_lines) - 2)

          lines =
            Enum.take(s.es_lines, s.es_cursor_line) ++
              [before_cursor <> first_inserted] ++
              middle_inserted ++
              [last_inserted <> after_cursor] ++
              Enum.drop(s.es_lines, s.es_cursor_line + 1)

          s = %{
            s
            | es_lines: lines,
              es_cursor_line: s.es_cursor_line + (length(inserted_lines) - 1)
          }

          set_cursor_col(s, byte_size(last_inserted))
        end
      end)

      notify_change(component)
    end
  end

  defp set_text_internal(component, text) do
    Ref.update(component.ref, fn s ->
      lines = String.split(text, "\n")
      lines = if lines == [], do: [""], else: lines

      s = %{
        s
        | es_lines: lines,
          es_cursor_line: length(lines) - 1,
          scroll_offset: 0
      }

      set_cursor_col(s, byte_size(get_line(s, s.es_cursor_line)))
    end)

    notify_change(component)
  end

  defp layout_text(s, content_width) do
    if is_editor_empty(s) do
      [%LayoutLine{ll_text: "", ll_has_cursor: true, ll_cursor_pos: 0}]
    else
      s.es_lines
      |> Enum.with_index()
      |> Enum.reduce([], fn {line, i}, acc ->
        is_current_line = i == s.es_cursor_line
        line_visible_width = Utils.visible_width(line)

        if line_visible_width <= content_width do
          layout_line =
            if is_current_line do
              %LayoutLine{
                ll_text: line,
                ll_has_cursor: true,
                ll_cursor_pos: s.es_cursor_col
              }
            else
              %LayoutLine{
                ll_text: line,
                ll_has_cursor: false,
                ll_cursor_pos: nil
              }
            end

          [layout_line | acc]
        else
          chunks = word_wrap_line(line, content_width)
          chunk_count = length(chunks)

          chunks
          |> Enum.with_index()
          |> Enum.reduce(acc, fn {chunk, chunk_index}, acc ->
            is_last_chunk = chunk_index == chunk_count - 1

            {has_cursor_in_chunk, adjusted_cursor_pos} =
              if is_current_line do
                cursor_pos = s.es_cursor_col

                if is_last_chunk do
                  {cursor_pos >= chunk.tc_start_index,
                   cursor_pos - chunk.tc_start_index}
                else
                  has_cursor =
                    cursor_pos >= chunk.tc_start_index and
                      cursor_pos < chunk.tc_end_index

                  if has_cursor do
                    adjusted = cursor_pos - chunk.tc_start_index
                    {true, min(adjusted, byte_size(chunk.tc_text))}
                  else
                    {false, 0}
                  end
                end
              else
                {false, 0}
              end

            layout_line = %LayoutLine{
              ll_text: chunk.tc_text,
              ll_has_cursor: has_cursor_in_chunk,
              ll_cursor_pos: (has_cursor_in_chunk && adjusted_cursor_pos) || nil
            }

            [layout_line | acc]
          end)
        end
      end)
      |> Enum.reverse()
    end
  end

  def render(component, width) do
    s = Component.state(component)

    if s.placeholder != "" and String.trim(get_text(component)) == "" do
      do_render_placeholder(component, s, width)
    else
      do_render(component, s, width)
    end
  end

  defp do_render_placeholder(component, s, width) do
    Ref.put(component.ref, %{
      s
      | last_width: max(1, width - 1),
        rendered_visible_line_count: 1
    })

    ph = Utils.truncate_to_width(s.placeholder, width, ellipsis: "")
    marker = if s.focused, do: Tui.cursor_marker(), else: ""

    styled =
      case Utils.graphemes(ph) do
        [first | _] ->
          rest =
            binary_part(ph, byte_size(first), byte_size(ph) - byte_size(first))

          cursor_char =
            if s.focused, do: Tui.render_fake_cursor(first), else: first

          marker <> cursor_char <> "\e[2m" <> rest <> "\e[0m"

        [] ->
          if s.focused,
            do: marker <> Tui.render_fake_cursor(" "),
            else: ""
      end

    pad = String.duplicate(" ", max(0, width - Utils.visible_width(styled)))
    [styled <> pad]
  end

  defp do_render(component, s, width) do
    max_padding = max(0, div(width - 1, 2))
    padding_x = min(s.padding_x, max_padding)
    content_width = max(1, width - padding_x * 2)
    layout_width = max(1, content_width - if(padding_x > 0, do: 0, else: 1))

    s = %{s | last_width: layout_width}
    layout_lines = layout_text(s, layout_width)
    terminal_rows = s.tui |> Tui.terminal() |> terminal_rows()
    max_visible_lines = max(5, div(terminal_rows * 3, 10))

    cursor_line_index =
      case Enum.find_index(layout_lines, & &1.ll_has_cursor) do
        nil -> 0
        idx -> idx
      end

    scroll_offset =
      cond do
        cursor_line_index < s.scroll_offset ->
          cursor_line_index

        cursor_line_index >= s.scroll_offset + max_visible_lines ->
          cursor_line_index - max_visible_lines + 1

        true ->
          s.scroll_offset
      end

    max_scroll_offset = max(0, length(layout_lines) - max_visible_lines)
    scroll_offset = max(0, min(scroll_offset, max_scroll_offset))

    visible_lines =
      layout_lines
      |> Enum.with_index()
      |> Enum.filter(fn {_, i} ->
        i >= scroll_offset and i < scroll_offset + max_visible_lines
      end)
      |> Enum.map(fn {line, _} -> line end)

    Ref.put(component.ref, %{
      s
      | scroll_offset: scroll_offset,
        rendered_visible_line_count: length(visible_lines)
    })

    result = []
    left_padding = String.duplicate(" ", padding_x)
    right_padding = left_padding

    result =
      if s.show_borders,
        do: [render_top_border(s, width, scroll_offset) | result],
        else: result

    emit_cursor_marker = s.focused

    visible_lines =
      Enum.map(visible_lines, fn layout_line ->
        render_layout_line(
          layout_line,
          emit_cursor_marker,
          content_width,
          left_padding,
          right_padding
        )
      end)

    result = result ++ visible_lines

    lines_below = length(layout_lines) - (scroll_offset + length(visible_lines))

    result =
      if s.show_borders,
        do: result ++ [render_bottom_border(s, width, lines_below)],
        else: result

    result
  end

  defp render_layout_line(
         layout_line,
         emit_cursor_marker,
         content_width,
         left_padding,
         right_padding
       ) do
    display_text = layout_line.ll_text
    line_visible_width = Utils.visible_width(layout_line.ll_text)

    {display_text, line_visible_width, cursor_in_padding} =
      if layout_line.ll_has_cursor and not is_nil(layout_line.ll_cursor_pos) do
        cursor_pos = layout_line.ll_cursor_pos
        before = binary_part(layout_line.ll_text, 0, cursor_pos)

        after_part =
          binary_part(
            layout_line.ll_text,
            cursor_pos,
            byte_size(layout_line.ll_text) - cursor_pos
          )

        marker = if emit_cursor_marker, do: Tui.cursor_marker(), else: ""

        if byte_size(after_part) > 0 do
          first_grapheme =
            case Utils.graphemes(after_part) do
              [g | _] -> g
              [] -> ""
            end

          rest_after =
            binary_part(
              after_part,
              byte_size(first_grapheme),
              byte_size(after_part) - byte_size(first_grapheme)
            )

          cursor = Tui.render_fake_cursor(first_grapheme)
          {before <> marker <> cursor <> rest_after, line_visible_width, false}
        else
          cursor = Tui.render_fake_cursor(" ")
          lw = line_visible_width + 1
          cursor_in_padding = lw > content_width and byte_size(left_padding) > 0
          {before <> marker <> cursor, lw, cursor_in_padding}
        end
      else
        {display_text, line_visible_width, false}
      end

    padding = String.duplicate(" ", max(0, content_width - line_visible_width))

    line_right_padding =
      if cursor_in_padding,
        do: binary_part(right_padding, 1, byte_size(right_padding) - 1),
        else: right_padding

    left_padding <> display_text <> padding <> line_right_padding
  end

  defp render_top_border(s, width, hidden_line_count) do
    border =
      if hidden_line_count > 0,
        do: create_scroll_border("↑", hidden_line_count, width),
        else: Tui.repeat("─", width)

    s.theme.et_border_color.(border)
  end

  defp render_bottom_border(s, width, hidden_line_count) do
    border =
      if hidden_line_count > 0,
        do: create_scroll_border("↓", hidden_line_count, width),
        else: Tui.repeat("─", width)

    s.theme.et_border_color.(border)
  end
end
