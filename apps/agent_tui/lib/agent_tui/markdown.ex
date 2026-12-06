defmodule AgentTui.Markdown do
  alias AgentTui.{Component, Tui, Theme, Utils}

  @reset "\e[0m"
  @bold_style "\e[1m"
  @italic_style "\e[3m"
  @code_span_style "\e[90m"
  @heading_style "\e[1;97m"
  @quote_prefix_style "\e[90m"
  @hr_style "\e[90m"
  @code_bg "\e[48;5;236m"

  defstruct source: "", cached_width: nil, cached_lines: nil

  def init(opts \\ []) do
    %__MODULE__{source: Keyword.get(opts, :text_value, "")}
  end

  def new(tui, opts \\ []), do: Tui.register(tui, __MODULE__, opts)

  def set_text(component, new_text) do
    Component.update(component, &set_text_state(&1, new_text))
  end

  def set_text_state(state, new_text) do
    if state.source == new_text do
      state
    else
      %{state | source: new_text, cached_width: nil, cached_lines: nil}
    end
  end

  def invalidate(component) do
    Component.update(component, fn state ->
      %{state | cached_width: nil, cached_lines: nil}
    end)
  end

  def get_text(component), do: Component.state(component).source

  def render(state, width, _env) do
    if state.cached_width == width and not is_nil(state.cached_lines) do
      {state.cached_lines, state}
    else
      lines = render_markdown(width, state.source)

      {lines,
       %{
         state
         | cached_width: width,
           cached_lines: lines
       }}
    end
  end

  def find_sub(s, pattern, from) do
    from = max(0, from)

    if from >= byte_size(s) do
      nil
    else
      case :binary.match(s, pattern, scope: {from, byte_size(s) - from}) do
        {pos, _len} -> pos
        :nomatch -> nil
      end
    end
  end

  def repeat(s, n), do: String.duplicate(s, max(0, n))

  def style_inline(text), do: style_inline(text, 0, [])

  defp style_inline(text, i, acc) when i >= byte_size(text),
    do: IO.iodata_to_binary(Enum.reverse(acc))

  defp style_inline(text, i, acc) do
    n = byte_size(text)
    c = :binary.at(text, i)

    cond do
      c == ?` ->
        case find_sub(text, "`", i + 1) do
          nil ->
            style_inline(text, i + 1, [c | acc])

          close ->
            content = binary_part(text, i + 1, close - i - 1)

            style_inline(text, close + 1, [
              @reset,
              content,
              @code_span_style | acc
            ])
        end

      c == ?* and i + 1 < n and :binary.at(text, i + 1) == ?* ->
        case find_sub(text, "**", i + 2) do
          nil ->
            style_inline(text, i + 2, ["**" | acc])

          close ->
            content = binary_part(text, i + 2, close - i - 2)

            style_inline(text, close + 2, [
              @reset,
              content,
              @bold_style | acc
            ])
        end

      c == ?* ->
        case find_sub(text, "*", i + 1) do
          nil ->
            style_inline(text, i + 1, [c | acc])

          close ->
            content = binary_part(text, i + 1, close - i - 1)

            style_inline(text, close + 1, [
              @reset,
              content,
              @italic_style | acc
            ])
        end

      c == ?[ ->
        mid = find_sub(text, "](", i + 1)

        case mid do
          nil ->
            style_inline(text, i + 1, [c | acc])

          mid ->
            case find_sub(text, ")", mid + 2) do
              nil ->
                style_inline(text, i + 1, [c | acc])

              close ->
                content = binary_part(text, i + 1, mid - i - 1)
                style_inline(text, close + 1, [content | acc])
            end
        end

      true ->
        style_inline(text, i + 1, [c | acc])
    end
  end

  def leading_whitespace(line), do: leading_whitespace(line, 0)

  defp leading_whitespace(line, i) do
    if i < byte_size(line) and
         (:binary.at(line, i) == ?\s or :binary.at(line, i) == ?\t) do
      leading_whitespace(line, i + 1)
    else
      i
    end
  end

  def count_leading_hashes(line), do: count_leading_hashes(line, 0)

  defp count_leading_hashes(line, i) do
    if i < byte_size(line) and :binary.at(line, i) == ?# do
      count_leading_hashes(line, i + 1)
    else
      i
    end
  end

  def is_hr(line) do
    stripped = String.trim(line)
    byte_size(stripped) >= 3 and only_hr_chars?(stripped)
  end

  defp only_hr_chars?(<<>>), do: true

  defp only_hr_chars?(<<c, rest::binary>>) when c in [?-, ?_, ?*],
    do: only_hr_chars?(rest)

  defp only_hr_chars?(_), do: false

  def split_table_row(line) do
    stripped =
      line
      |> String.trim()
      |> chop_prefix("|")
      |> chop_suffix("|")

    {cells, buf} = split_table_row_loop(stripped, [], <<>>, false, false)
    Enum.reverse([String.trim(buf) | cells])
  end

  defp split_table_row_loop(<<>>, cells, buf, _in_code, _escaped),
    do: {cells, buf}

  defp split_table_row_loop(<<c, rest::binary>>, cells, buf, _in_code, true),
    do: split_table_row_loop(rest, cells, buf <> <<c>>, false, false)

  defp split_table_row_loop(<<?\\, rest::binary>>, cells, buf, in_code, false),
    do: split_table_row_loop(rest, cells, buf, in_code, true)

  defp split_table_row_loop(<<?`, rest::binary>>, cells, buf, in_code, false),
    do: split_table_row_loop(rest, cells, buf <> "`", not in_code, false)

  defp split_table_row_loop(<<?|, rest::binary>>, cells, buf, in_code, false) do
    if in_code do
      split_table_row_loop(rest, cells, buf <> "|", in_code, false)
    else
      split_table_row_loop(rest, [String.trim(buf) | cells], "", in_code, false)
    end
  end

  defp split_table_row_loop(<<c, rest::binary>>, cells, buf, in_code, false),
    do: split_table_row_loop(rest, cells, buf <> <<c>>, in_code, false)

  defp chop_prefix(s, prefix) do
    if String.starts_with?(s, prefix) do
      binary_part(s, byte_size(prefix), byte_size(s) - byte_size(prefix))
    else
      s
    end
  end

  defp chop_suffix(s, suffix) do
    if String.ends_with?(s, suffix) and byte_size(s) >= byte_size(suffix) do
      binary_part(s, 0, byte_size(s) - byte_size(suffix))
    else
      s
    end
  end

  def is_table_delimiter_row(line) do
    cells = split_table_row(line)

    cells != [] and
      Enum.all?(cells, fn cell ->
        cell = chop_prefix(cell, ":")
        cell = chop_suffix(cell, ":")
        byte_size(cell) >= 1 and all_dashes?(cell)
      end)
  end

  defp all_dashes?(<<>>), do: true
  defp all_dashes?(<<?-, rest::binary>>), do: all_dashes?(rest)
  defp all_dashes?(_), do: false

  def alignment_of_cell(cell) do
    left = String.starts_with?(cell, ":")
    right = String.ends_with?(cell, ":")

    cond do
      left and right -> :center
      right -> :right
      true -> :left
    end
  end

  def table_column_count(line), do: length(split_table_row(line))

  def is_table_start(lines, index) do
    header = Enum.at(lines, index)
    delimiter = Enum.at(lines, index + 1)

    not is_nil(header) and not is_nil(delimiter) and
      String.contains?(header, "|") and
      is_table_delimiter_row(delimiter) and
      table_column_count(header) == table_column_count(delimiter)
  end

  def parse_ordered_item(s) do
    {end_of_digits, number} = parse_ordered_digits(s, 0, 0)
    n = byte_size(s)

    cond do
      end_of_digits == 0 or end_of_digits + 1 >= n ->
        nil

      :binary.at(s, end_of_digits) != ?. ->
        nil

      :binary.at(s, end_of_digits + 1) != ?\s ->
        nil

      true ->
        {number, binary_part(s, end_of_digits + 2, n - end_of_digits - 2)}
    end
  end

  defp parse_ordered_digits(s, i, acc) do
    if i < byte_size(s) and ?0 <= :binary.at(s, i) and :binary.at(s, i) <= ?9 do
      parse_ordered_digits(s, i + 1, acc * 10 + (:binary.at(s, i) - ?0))
    else
      {i, acc}
    end
  end

  def parse_blocks(text) do
    lines = String.split(text, "\n")
    count = length(lines)

    {blocks, paragraph, in_code, code_lines} =
      parse_blocks_loop(lines, count, 0, [], [], false, [])

    {blocks, _} = flush_paragraph(blocks, paragraph)

    {blocks, _} =
      if in_code, do: flush_code(blocks, code_lines), else: {blocks, []}

    Enum.reverse(blocks)
  end

  defp parse_blocks_loop(
         _lines,
         count,
         i,
         blocks,
         paragraph,
         in_code,
         code_lines
       )
       when i >= count,
       do: {blocks, paragraph, in_code, code_lines}

  defp parse_blocks_loop(
         lines,
         count,
         i,
         blocks,
         paragraph,
         in_code,
         code_lines
       ) do
    line = Enum.at(lines, i)

    {blocks, paragraph, in_code, code_lines, next} =
      cond do
        in_code ->
          if String.starts_with?(line, "```") do
            {blocks, _} = flush_code(blocks, code_lines)
            {blocks, paragraph, false, [], i + 1}
          else
            {blocks, paragraph, true, [line | code_lines], i + 1}
          end

        String.starts_with?(line, "```") ->
          {blocks, _} = flush_paragraph(blocks, paragraph)
          {blocks, [], true, [], i + 1}

        String.trim(line) == "" ->
          {blocks, _} = flush_paragraph(blocks, paragraph)
          {blocks, [], false, [], i + 1}

        is_table_start(lines, i) ->
          {blocks, _} = flush_paragraph(blocks, paragraph)
          header = split_table_row(line)
          delimiter = Enum.at(lines, i + 1)

          alignments =
            Enum.map(split_table_row(delimiter), &alignment_of_cell/1)

          {rows, j} = collect_table_rows(lines, count, i + 2, [])
          {[{:table, header, alignments, rows} | blocks], [], false, [], j}

        is_hr(line) ->
          {blocks, _} = flush_paragraph(blocks, paragraph)
          {[:hr | blocks], [], false, [], i + 1}

        true ->
          ws = leading_whitespace(line)
          stripped = String.trim(line)
          level = count_leading_hashes(stripped)

          cond do
            level > 0 and level <= 4 and level < byte_size(stripped) and
                :binary.at(stripped, level) == ?\s ->
              {blocks, _} = flush_paragraph(blocks, paragraph)

              heading =
                String.trim(
                  binary_part(stripped, level, byte_size(stripped) - level)
                )

              {[{:heading, level, heading} | blocks], [], false, [], i + 1}

            String.starts_with?(stripped, "> ") ->
              {blocks, _} = flush_paragraph(blocks, paragraph)

              quote_text =
                binary_part(stripped, 2, byte_size(stripped) - 2)

              {[{:quote, quote_text} | blocks], [], false, [], i + 1}

            String.starts_with?(stripped, "- ") or
                (String.starts_with?(stripped, "* ") and
                   is_nil(parse_ordered_item(stripped)) and not is_hr(line)) ->
              {blocks, _} = flush_paragraph(blocks, paragraph)

              item =
                binary_part(stripped, 2, byte_size(stripped) - 2)

              {[{:uitem, div(ws, 2), item} | blocks], [], false, [], i + 1}

            true ->
              case parse_ordered_item(stripped) do
                {number, content} ->
                  {blocks, _} = flush_paragraph(blocks, paragraph)

                  {[{:oitem, div(ws, 2), number, content} | blocks], [], false,
                   [], i + 1}

                nil ->
                  {blocks, [line | paragraph], false, [], i + 1}
              end
          end
      end

    parse_blocks_loop(
      lines,
      count,
      next,
      blocks,
      paragraph,
      in_code,
      code_lines
    )
  end

  defp collect_table_rows(_lines, count, j, acc) when j >= count,
    do: {Enum.reverse(acc), j}

  defp collect_table_rows(lines, count, j, acc) do
    line = Enum.at(lines, j)

    if String.trim(line) != "" and String.contains?(line, "|") do
      collect_table_rows(lines, count, j + 1, [split_table_row(line) | acc])
    else
      {Enum.reverse(acc), j}
    end
  end

  defp flush_paragraph(blocks, paragraph) do
    if paragraph == [] do
      {blocks, []}
    else
      {[{:paragraph, Enum.join(Enum.reverse(paragraph), " ")} | blocks], []}
    end
  end

  defp flush_code(blocks, code_lines) do
    {[{:code, Enum.join(Enum.reverse(code_lines), "\n")} | blocks], []}
  end

  defp table_border(s), do: Theme.blue(s)

  defp pad_cell(text, width, align) do
    text =
      if Utils.visible_width(text) <= width do
        text
      else
        Utils.truncate_to_width(text, width, ellipsis: "…")
      end

    padding = max(0, width - Utils.visible_width(text))

    case align do
      :left ->
        text <> String.duplicate(" ", padding)

      :right ->
        String.duplicate(" ", padding) <> text

      :center ->
        left = div(padding, 2)

        String.duplicate(" ", left) <>
          text <> String.duplicate(" ", padding - left)
    end
  end

  defp render_table(width, header, alignments, rows) do
    ncols =
      Enum.reduce([header | rows], 0, fn row, acc -> max(acc, length(row)) end)

    if ncols == 0 do
      []
    else
      normalize = fn cells ->
        Enum.map(0..(ncols - 1), fn i -> Enum.at(cells, i) || "" end)
      end

      header_cells =
        Enum.map(normalize.(header), fn cell ->
          Theme.bold(style_inline(cell))
        end)

      rows_cells =
        Enum.map(rows, fn row -> Enum.map(normalize.(row), &style_inline/1) end)

      alignments =
        Enum.map(0..(ncols - 1), fn i -> Enum.at(alignments, i) || :left end)

      overhead = 3 * ncols + 1

      if width < overhead + ncols do
        separator = Theme.dim(repeat("─", max(1, width)))

        render_plain_row = fn cells ->
          Utils.wrap_text_with_ansi(Enum.join(cells, " | "), width)
        end

        render_plain_row.(header_cells) ++
          [separator] ++
          Enum.flat_map(rows_cells, fn row ->
            render_plain_row.(row) ++ [separator]
          end)
      else
        widths =
          [header_cells | rows_cells]
          |> Enum.reduce(List.duplicate(1, ncols), fn cells, widths ->
            Enum.with_index(cells, fn cell, i ->
              {i, max(Enum.at(widths, i), Utils.visible_width(cell))}
            end)
            |> Enum.reduce(widths, fn {i, w}, acc ->
              List.replace_at(acc, i, w)
            end)
          end)
          |> shrink_widths(width - overhead)

        border_line = fn left, mid, right ->
          parts =
            Enum.map(0..(ncols - 1), fn i ->
              table_border(repeat("─", Enum.at(widths, i) + 2))
            end)

          table_border(left) <>
            Enum.join(parts, table_border(mid)) <> table_border(right)
        end

        bar = table_border("│")

        render_row = fn cells ->
          cell_lines =
            Enum.map(0..(ncols - 1), fn i ->
              cell = Enum.at(cells, i) || ""
              Utils.wrap_text_with_ansi(cell, max(1, Enum.at(widths, i)))
            end)

          height =
            Enum.reduce(cell_lines, 1, fn lines, acc ->
              max(acc, length(lines))
            end)

          Enum.map(0..(height - 1), fn line ->
            cells =
              Enum.map(0..(ncols - 1), fn i ->
                text = Enum.at(Enum.at(cell_lines, i), line) || ""
                pad_cell(text, Enum.at(widths, i), Enum.at(alignments, i))
              end)

            bar <> " " <> Enum.join(cells, " " <> bar <> " ") <> " " <> bar
          end)
        end

        top = border_line.("┌", "┬", "┐")
        bottom = border_line.("└", "┴", "┘")
        middle = border_line.("├", "┼", "┤")

        row_lines = Enum.map(rows_cells, render_row)

        body =
          case row_lines do
            [] ->
              []

            [first | rest] ->
              Enum.reduce(rest, first, fn row, acc -> acc ++ [middle] ++ row end)
          end

        [top] ++ render_row.(header_cells) ++ [middle] ++ body ++ [bottom]
      end
    end
  end

  defp shrink_widths(widths, available) do
    if Enum.sum(widths) > available do
      {widest, _widest_width} =
        Enum.reduce(Enum.with_index(widths), {-1, 1}, fn {w, i}, {bi, bw} ->
          if w > bw, do: {i, w}, else: {bi, bw}
        end)

      if widest == -1 do
        widths
      else
        shrink_widths(List.update_at(widths, widest, &(&1 - 1)), available)
      end
    else
      widths
    end
  end

  def render_block(width, block) do
    case block do
      {:paragraph, text} ->
        Utils.wrap_text_with_ansi(style_inline(text), width)

      {:heading, _level, text} ->
        styled = @heading_style <> style_inline(text) <> @reset
        Utils.wrap_text_with_ansi(styled, width)

      {:code, body} ->
        Enum.map(String.split(body, "\n"), fn line ->
          Utils.apply_background_to_line("  " <> line, width, fn t ->
            @code_bg <> t <> @reset
          end)
        end)

      {:uitem, indent, text} ->
        marker = String.duplicate(" ", indent * 2) <> "• "

        wrap_list_item(
          Utils.wrap_text_with_ansi(
            style_inline(text),
            max(1, width - byte_size(marker))
          ),
          marker
        )

      {:oitem, indent, number, text} ->
        marker =
          String.duplicate(" ", indent * 2) <> Integer.to_string(number) <> ". "

        wrap_list_item(
          Utils.wrap_text_with_ansi(
            style_inline(text),
            max(1, width - byte_size(marker))
          ),
          marker
        )

      {:quote, text} ->
        wrapped =
          Utils.wrap_text_with_ansi(style_inline(text), max(1, width - 2))

        Enum.map(wrapped, fn line ->
          @quote_prefix_style <> "│" <> @reset <> " " <> line
        end)

      :hr ->
        [@hr_style <> repeat("─", width) <> @reset]

      {:table, header, alignments, rows} ->
        render_table(width, header, alignments, rows)
    end
  end

  defp wrap_list_item(wrapped, marker) do
    case wrapped do
      [] ->
        []

      [first | rest] ->
        [
          marker <> first
          | Enum.map(rest, fn line ->
              String.duplicate(" ", byte_size(marker)) <> line
            end)
        ]
    end
  end

  def render_markdown_lines(width, text) do
    case parse_blocks(text) do
      [] -> [""]
      blocks -> join_blocks(blocks, width)
    end
  end

  def render_markdown(width, text), do: render_markdown_lines(width, text)

  defp join_blocks([], _width), do: []

  defp join_blocks([block | rest], width) do
    lines = render_block(width, block)

    cond do
      rest == [] ->
        lines

      list_block?(block) and list_block?(hd(rest)) ->
        lines ++ join_blocks(rest, width)

      true ->
        lines ++ [""] ++ join_blocks(rest, width)
    end
  end

  defp list_block?({:uitem, _, _}), do: true
  defp list_block?({:oitem, _, _, _}), do: true
  defp list_block?(_), do: false
end
