defmodule AgentTui.Utils do
  alias AgentTui.Width

  @width_cache_key :agent_tui_width_cache
  @width_cache_limit 512

  def ansi_code_length(s, pos) do
    n = byte_size(s)

    if pos >= n or :binary.at(s, pos) != 0x1B do
      0
    else
      if pos + 1 >= n do
        0
      else
        case :binary.at(s, pos + 1) do
          ?[ -> csi_length(s, pos + 2, pos, n)
          ch when ch in [?], ?_] -> osc_length(s, pos + 2, pos, n)
          _ -> 0
        end
      end
    end
  end

  defp csi_length(s, j, pos, n) do
    if j >= n do
      0
    else
      case :binary.at(s, j) do
        ch when ch in [?m, ?G, ?K, ?H, ?J] -> j + 1 - pos
        _ -> csi_length(s, j + 1, pos, n)
      end
    end
  end

  defp osc_length(s, j, pos, n) do
    if j >= n do
      0
    else
      c = :binary.at(s, j)

      cond do
        c == 0x07 ->
          j + 1 - pos

        c == 0x1B and j + 1 < n and :binary.at(s, j + 1) == 0x5C ->
          j + 2 - pos

        true ->
          osc_length(s, j + 1, pos, n)
      end
    end
  end

  def extract_ansi_code(s, pos) do
    len = ansi_code_length(s, pos)

    if len > 0 do
      {binary_part(s, pos, len), len}
    else
      nil
    end
  end

  def extract_ansi_codes(s) do
    extract_ansi_codes(s, 0, [])
    |> Enum.reverse()
    |> IO.iodata_to_binary()
  end

  defp extract_ansi_codes(s, i, acc) do
    n = byte_size(s)

    if i >= n do
      acc
    else
      len = ansi_code_length(s, i)

      if len > 0 do
        extract_ansi_codes(s, i + len, [binary_part(s, i, len) | acc])
      else
        extract_ansi_codes(s, i + 1, acc)
      end
    end
  end

  def strip_terminal_sequences(s) do
    if not String.contains?(s, "\e") do
      s
    else
      strip_sequences(s, 0, [])
      |> Enum.reverse()
      |> IO.iodata_to_binary()
    end
  end

  defp strip_sequences(s, i, acc) do
    n = byte_size(s)

    if i >= n do
      acc
    else
      len = ansi_code_length(s, i)

      if len > 0 do
        strip_sequences(s, i + len, acc)
      else
        strip_sequences(s, i + 1, [:binary.at(s, i) | acc])
      end
    end
  end

  def is_printable_ascii(s) do
    printable_ascii?(s)
  end

  defp printable_ascii?(s) do
    printable_ascii_loop(s)
  end

  defp printable_ascii_loop(<<>>), do: true

  defp printable_ascii_loop(<<c, rest::binary>>)
       when c >= 0x20 and c <= 0x7E,
       do: printable_ascii_loop(rest)

  defp printable_ascii_loop(<<_, _::binary>>), do: false

  def replace_control_characters(s) do
    replace_control_characters(s, false, [])
    |> Enum.reverse()
    |> IO.iodata_to_binary()
  end

  defp replace_control_characters(<<>>, _last_space, acc), do: acc

  defp replace_control_characters(<<cp::utf8, rest::binary>>, last_space, acc) do
    if is_control(cp) do
      if last_space do
        replace_control_characters(rest, true, acc)
      else
        replace_control_characters(rest, true, [?\s | acc])
      end
    else
      replace_control_characters(rest, false, [<<cp::utf8>> | acc])
    end
  end

  defp replace_control_characters(<<b, rest::binary>>, _last_space, acc) do
    replace_control_characters(rest, false, [<<b>> | acc])
  end

  defp is_control(cp), do: cp <= 0x1F or (cp >= 0x7F and cp <= 0x9F)

  def graphemes(s) do
    if s != "" and is_printable_ascii(s) do
      for <<c <- s>>, do: <<c>>
    else
      String.graphemes(s)
    end
  end

  def words(s) do
    segment_words(s, [])
  end

  defp segment_words(<<>>, acc),
    do: acc |> Enum.reverse() |> Enum.reject(&(&1 == ""))

  defp segment_words(s, acc) do
    {_class, chunk, rest} = word_run(s)
    segment_words(rest, [chunk | acc])
  end

  defp word_run(s) do
    {cp, rest} = next_codepoint(s)
    class = word_class(cp)
    word_run(rest, class, [cp], class)
  end

  defp word_run(<<>>, class, acc, _initial), do: {class, acc_to_binary(acc), ""}

  defp word_run(s, class, acc, initial) do
    {cp, rest} = next_codepoint(s)

    if word_class(cp) == class do
      word_run(rest, class, [cp | acc], initial)
    else
      {initial, acc_to_binary(acc), s}
    end
  end

  defp word_class(cp) do
    cond do
      Width.whitespace?(cp) -> :space
      letter_or_digit?(cp) -> :word
      true -> :other
    end
  end

  defp letter_or_digit?(cp) do
    cp in ?a..?z or cp in ?A..?Z or cp in ?0..?9 or cp > 0x7F
  end

  defp next_codepoint(<<cp::utf8, rest::binary>>), do: {cp, rest}
  defp next_codepoint(<<b, rest::binary>>), do: {b, rest}

  defp acc_to_binary(acc) do
    acc |> Enum.reverse() |> IO.iodata_to_binary()
  end

  def decode_uchars(s) do
    to_charlist(s)
  end

  def codepoint_width(cp) do
    case cp do
      0x09 -> 3
      _ -> Width.width(cp)
    end
  end

  def is_emoji_ish(cp) do
    (cp >= 0x1F000 and cp <= 0x1FBFF) or
      (cp >= 0x2300 and cp <= 0x23FF) or
      (cp >= 0x2600 and cp <= 0x27BF) or
      (cp >= 0x2B50 and cp <= 0x2B55)
  end

  def cluster_width(cluster) do
    cps = decode_uchars(cluster)
    total = Enum.sum(Enum.map(cps, &codepoint_width/1))

    cond do
      total == 0 ->
        0

      Enum.any?(cps, fn cp ->
        cp == 0x200D or cp == 0xFE0F or (cp >= 0x1F1E6 and cp <= 0x1F1FF)
      end) ->
        2

      match?([_ | [_ | _]], cps) and is_emoji_ish(hd(cps)) ->
        2

      true ->
        total
    end
  end

  def ascii_visible_width(s) do
    ascii_visible_width(s, 0, 0)
  end

  defp ascii_visible_width(s, i, w) do
    n = byte_size(s)

    if i >= n do
      w
    else
      c = :binary.at(s, i)

      cond do
        c >= 0x20 and c <= 0x7E ->
          ascii_visible_width(s, i + 1, w + 1)

        c == 0x09 ->
          ascii_visible_width(s, i + 1, w + 3)

        c == 0x1B ->
          len = ansi_code_length(s, i)

          if len == 0 do
            nil
          else
            ascii_visible_width(s, i + len, w)
          end

        true ->
          nil
      end
    end
  end

  def visible_width(str) do
    if str == "" do
      0
    else
      case ascii_visible_width(str) do
        nil ->
          case width_cache_get(str) do
            nil ->
              width =
                str
                |> strip_terminal_sequences()
                |> graphemes()
                |> Enum.reduce(0, fn g, acc -> acc + cluster_width(g) end)

              width_cache_put(str, width)
              width

            w ->
              w
          end

        w ->
          w
      end
    end
  end

  defp width_cache_get(str) do
    case :erlang.get(@width_cache_key) do
      :undefined -> nil
      {cache, _count} -> Map.get(cache, str)
    end
  end

  defp width_cache_put(str, width) do
    {cache, count} =
      case :erlang.get(@width_cache_key) do
        :undefined -> {%{}, 0}
        {cache, count} -> {cache, count}
      end

    cache =
      if count >= @width_cache_limit,
        do: %{str => width},
        else: Map.put(cache, str, width)

    :erlang.put(@width_cache_key, {cache, count + 1})
    :ok
  end

  def cjk_break(s) do
    case s do
      <<cp::utf8, _::binary>> -> Width.cjk?(cp)
      _ -> false
    end
  end

  def is_whitespace_char(s) do
    case s do
      <<cp::utf8, _::binary>> -> Width.whitespace?(cp)
      _ -> false
    end
  end

  def is_punctuation_char(s) do
    byte_size(s) == 1 and
      String.contains?("(){}[]<>.,;:'\"!?+-=*/\\|&%^$#@~`", s)
  end

  def parse_sgr_int(s) do
    if s == "" do
      nil
    else
      case Integer.parse(s) do
        {value, ""} ->
          if String.match?(s, ~r/^[0-9]+$/), do: value, else: nil

        _ ->
          nil
      end
    end
  end

  defmodule AnsiTracker do
    defstruct bold: false,
              dim: false,
              italic: false,
              underline: false,
              blink: false,
              inverse: false,
              hidden: false,
              strikethrough: false,
              fg_color: nil,
              bg_color: nil

    def create do
      %__MODULE__{}
    end

    def reset(_t) do
      %__MODULE__{}
    end

    def process(t, ansi_code) do
      n = byte_size(ansi_code)

      if n >= 3 and :binary.at(ansi_code, 0) == 0x1B and
           :binary.at(ansi_code, 1) == 0x5B and
           :binary.at(ansi_code, n - 1) == 0x6D do
        params = binary_part(ansi_code, 2, n - 3)

        if params == "" or params == "0" do
          reset(t)
        else
          arr = String.split(params, ";")
          do_process(t, arr, 0)
        end
      else
        t
      end
    end

    defp do_process(t, arr, i) do
      case Enum.fetch(arr, i) do
        :error ->
          t

        {:ok, param} ->
          {t, advance} = apply_param(t, arr, i, param)
          do_process(t, arr, i + advance)
      end
    end

    defp apply_param(t, arr, i, param) do
      case AgentTui.Utils.parse_sgr_int(param) do
        nil ->
          {t, 1}

        code when code == 38 or code == 48 ->
          alen = length(arr)
          next = Enum.at(arr, i + 1)

          cond do
            i + 2 < alen and next == "5" ->
              s = arr |> Enum.slice(i, 3) |> Enum.join(";")

              t =
                if code == 38, do: %{t | fg_color: s}, else: %{t | bg_color: s}

              {t, 3}

            i + 4 < alen and next == "2" ->
              s = arr |> Enum.slice(i, 5) |> Enum.join(";")

              t =
                if code == 38, do: %{t | fg_color: s}, else: %{t | bg_color: s}

              {t, 5}

            true ->
              {t, 1}
          end

        code ->
          {apply_code(t, code), 1}
      end
    end

    defp apply_code(t, code) do
      case code do
        0 ->
          reset(t)

        1 ->
          %{t | bold: true}

        2 ->
          %{t | dim: true}

        3 ->
          %{t | italic: true}

        4 ->
          %{t | underline: true}

        5 ->
          %{t | blink: true}

        7 ->
          %{t | inverse: true}

        8 ->
          %{t | hidden: true}

        9 ->
          %{t | strikethrough: true}

        21 ->
          %{t | bold: false}

        22 ->
          %{t | bold: false, dim: false}

        23 ->
          %{t | italic: false}

        24 ->
          %{t | underline: false}

        25 ->
          %{t | blink: false}

        27 ->
          %{t | inverse: false}

        28 ->
          %{t | hidden: false}

        29 ->
          %{t | strikethrough: false}

        39 ->
          %{t | fg_color: nil}

        49 ->
          %{t | bg_color: nil}

        c when (c >= 30 and c <= 37) or (c >= 90 and c <= 97) ->
          %{t | fg_color: Integer.to_string(c)}

        c when (c >= 40 and c <= 47) or (c >= 100 and c <= 107) ->
          %{t | bg_color: Integer.to_string(c)}

        _ ->
          t
      end
    end

    def get_active_codes(t) do
      codes =
        [
          if(t.bold, do: ["1"], else: []),
          if(t.dim, do: ["2"], else: []),
          if(t.italic, do: ["3"], else: []),
          if(t.underline, do: ["4"], else: []),
          if(t.blink, do: ["5"], else: []),
          if(t.inverse, do: ["7"], else: []),
          if(t.hidden, do: ["8"], else: []),
          if(t.strikethrough, do: ["9"], else: []),
          if(t.fg_color, do: [t.fg_color], else: []),
          if(t.bg_color, do: [t.bg_color], else: [])
        ]
        |> Enum.concat()

      case codes do
        [] -> ""
        codes -> "\e[" <> Enum.join(codes, ";") <> "m"
      end
    end

    def get_active_background_code(t) do
      case t.bg_color do
        nil -> ""
        c -> "\e[" <> c <> "m"
      end
    end

    def has_active_codes(t) do
      t.bold or t.dim or t.italic or t.underline or t.blink or t.inverse or
        t.hidden or t.strikethrough or not is_nil(t.fg_color) or
        not is_nil(t.bg_color)
    end

    def get_line_end_reset(t) do
      reset = ""
      reset = if t.underline, do: reset <> "\e[24m", else: reset
      if t.strikethrough, do: reset <> "\e[29m", else: reset
    end
  end

  def update_tracker_from_text(text, tracker) do
    update_tracker(text, 0, tracker)
  end

  defp update_tracker(text, i, tracker) do
    n = byte_size(text)

    if i >= n do
      tracker
    else
      len = ansi_code_length(text, i)

      if len > 0 do
        update_tracker(
          text,
          i + len,
          AnsiTracker.process(tracker, binary_part(text, i, len))
        )
      else
        update_tracker(text, i + 1, tracker)
      end
    end
  end

  def split_lines(text) do
    split_lines(text, [], [])
    |> Enum.reverse()
  end

  defp split_lines(<<>>, cur, acc) do
    [IO.iodata_to_binary(Enum.reverse(cur)) | acc]
  end

  defp split_lines(<<"\n", rest::binary>>, cur, acc) do
    split_lines(rest, [], [IO.iodata_to_binary(Enum.reverse(cur)) | acc])
  end

  defp split_lines(<<"\r\n", rest::binary>>, cur, acc) do
    split_lines(rest, [], [IO.iodata_to_binary(Enum.reverse(cur)) | acc])
  end

  defp split_lines(<<"\r", rest::binary>>, cur, acc) do
    split_lines(rest, [], [IO.iodata_to_binary(Enum.reverse(cur)) | acc])
  end

  defp split_lines(<<c, rest::binary>>, cur, acc) do
    split_lines(rest, [c | cur], acc)
  end

  def trim_end(s) do
    n = byte_size(s)
    k = find_trim_end(s, n)

    if k == n do
      s
    else
      binary_part(s, 0, k)
    end
  end

  defp find_trim_end(_s, 0), do: 0

  defp find_trim_end(s, k) do
    c = :binary.at(s, k - 1)

    if c == 0x20 or (c >= 0x09 and c <= 0x0D) do
      find_trim_end(s, k - 1)
    else
      k
    end
  end

  def is_whitespace_token(token) do
    whitespace_token_loop(token, 0)
  end

  defp whitespace_token_loop(token, i) do
    n = byte_size(token)

    if i >= n do
      true
    else
      c = :binary.at(token, i)

      cond do
        c == 0x1B ->
          len = ansi_code_length(token, i)

          if len == 0 do
            false
          else
            whitespace_token_loop(token, i + len)
          end

        c == 0x20 or (c >= 0x09 and c <= 0x0D) ->
          whitespace_token_loop(token, i + 1)

        c < 0x80 ->
          false

        true ->
          case token do
            <<_::binary-size(^i), cp::utf8, rest::binary>> ->
              if Width.whitespace?(cp) do
                whitespace_token_loop(rest, 0)
              else
                false
              end

            _ ->
              false
          end
      end
    end
  end

  def split_into_tokens_with_ansi(text) do
    {tokens, current, pending, _kind} =
      split_tokens(text, 0, [], [], [], :none)

    pending = IO.iodata_to_binary(Enum.reverse(pending))

    {tokens, current} =
      if pending != "" do
        if current != [] do
          {tokens, [pending | current]}
        else
          case tokens do
            [last | rest] ->
              {[last <> pending | rest], current}

            [] ->
              {tokens, [pending | current]}
          end
        end
      else
        {tokens, current}
      end

    current = IO.iodata_to_binary(Enum.reverse(current))

    tokens =
      if current != "" do
        [current | tokens]
      else
        tokens
      end

    Enum.reverse(tokens)
  end

  defp split_tokens(text, i, tokens, current, pending, kind) do
    n = byte_size(text)

    if i >= n do
      {tokens, current, pending, kind}
    else
      len = ansi_code_length(text, i)

      if len > 0 do
        split_tokens(
          text,
          i + len,
          tokens,
          current,
          [binary_part(text, i, len) | pending],
          kind
        )
      else
        {chunk_end, chunk} = plain_chunk(text, i, n)
        ascii = is_printable_ascii(chunk)

        segments =
          if ascii do
            for <<c <- chunk>>, do: <<c>>
          else
            graphemes(chunk)
          end

        {tokens, current, pending, kind} =
          Enum.reduce(
            segments,
            {tokens, current, pending, kind},
            fn segment, {tokens, current, pending, kind} ->
              segment_is_space = segment == " "

              if not ascii and not segment_is_space and cjk_break(segment) do
                {tokens, current} = flush_current(tokens, current)
                pending_bin = IO.iodata_to_binary(Enum.reverse(pending))
                current = [pending_bin | current]
                token = IO.iodata_to_binary(Enum.reverse([segment | current]))
                {[token | tokens], [], [], :none}
              else
                segment_kind = if segment_is_space, do: :space, else: :word

                {tokens, current} =
                  if current != [] and kind_differs?(kind, segment_kind) do
                    flush_current(tokens, current)
                  else
                    {tokens, current}
                  end

                pending_bin = IO.iodata_to_binary(Enum.reverse(pending))
                current = [segment, pending_bin | current]
                {tokens, current, [], segment_kind}
              end
            end
          )

        split_tokens(text, chunk_end, tokens, current, pending, kind)
      end
    end
  end

  defp flush_current(tokens, current) do
    if current != [] do
      {[IO.iodata_to_binary(Enum.reverse(current)) | tokens], []}
    else
      {tokens, current}
    end
  end

  defp kind_differs?(:space, :word), do: true
  defp kind_differs?(:word, :space), do: true
  defp kind_differs?(_, _), do: false

  defp plain_chunk(text, i, n) do
    plain_chunk(text, i, n, i)
  end

  defp plain_chunk(text, end_, n, start) do
    if end_ < n and ansi_code_length(text, end_) == 0 do
      plain_chunk(text, end_ + 1, n, start)
    else
      {end_, binary_part(text, start, end_ - start)}
    end
  end

  def break_long_word(word, width, tracker) do
    current = [AnsiTracker.get_active_codes(tracker)]

    {lines, current, _current_width, tracker} =
      break_word(word, 0, [], current, 0, width, tracker)

    current_bin = IO.iodata_to_binary(Enum.reverse(current))

    lines =
      if current_bin != "" do
        [current_bin | lines]
      else
        lines
      end

    lines =
      case Enum.reverse(lines) do
        [] -> [""]
        ls -> ls
      end

    {lines, tracker}
  end

  defp break_word(word, i, lines, current, current_width, width, tracker) do
    n = byte_size(word)

    if i >= n do
      {lines, current, current_width, tracker}
    else
      len = ansi_code_length(word, i)

      if len > 0 do
        code = binary_part(word, i, len)

        break_word(
          word,
          i + len,
          lines,
          [code | current],
          current_width,
          width,
          AnsiTracker.process(tracker, code)
        )
      else
        {end_, portion} = plain_chunk(word, i, n)

        {lines, current, current_width, tracker} =
          break_graphemes(
            graphemes(portion),
            lines,
            current,
            current_width,
            width,
            tracker
          )

        break_word(word, end_, lines, current, current_width, width, tracker)
      end
    end
  end

  defp break_graphemes([], lines, current, current_width, _width, tracker) do
    {lines, current, current_width, tracker}
  end

  defp break_graphemes(
         [g | rest],
         lines,
         current,
         current_width,
         width,
         tracker
       ) do
    gw = cluster_width(g)

    if current_width + gw > width do
      reset = AnsiTracker.get_line_end_reset(tracker)
      current = if reset != "", do: [reset | current], else: current
      line = IO.iodata_to_binary(Enum.reverse(current))
      current = [AnsiTracker.get_active_codes(tracker)]
      break_graphemes(rest, [line | lines], [g | current], gw, width, tracker)
    else
      break_graphemes(
        rest,
        lines,
        [g | current],
        current_width + gw,
        width,
        tracker
      )
    end
  end

  def wrap_single_line(line, width) do
    cond do
      line == "" ->
        [""]

      visible_width(line) <= width ->
        [line]

      true ->
        tokens = split_into_tokens_with_ansi(line)

        {wrapped, current, _tracker} =
          wrap_tokens(tokens, width, AnsiTracker.create(), [], [], 0)

        current_bin = IO.iodata_to_binary(Enum.reverse(current))

        wrapped =
          if current_bin != "" do
            [current_bin | wrapped]
          else
            wrapped
          end

        case Enum.reverse(wrapped) do
          [] -> [""]
          ls -> Enum.map(ls, &trim_end/1)
        end
    end
  end

  defp wrap_tokens([], _width, tracker, wrapped, current, _current_len) do
    {wrapped, current, tracker}
  end

  defp wrap_tokens(
         [token | rest],
         width,
         tracker,
         wrapped,
         current,
         current_len
       ) do
    token_len = visible_width(token)
    is_ws = is_whitespace_token(token)

    if token_len > width and not is_ws do
      wrapped =
        if current != [] do
          trimmed = trim_end(IO.iodata_to_binary(Enum.reverse(current)))
          reset = AnsiTracker.get_line_end_reset(tracker)
          [trimmed <> reset | wrapped]
        else
          wrapped
        end

      {broken, tracker} = break_long_word(token, width, tracker)
      {wrapped, current} = push_broken(broken, wrapped)

      current_len = visible_width(IO.iodata_to_binary(Enum.reverse(current)))
      wrap_tokens(rest, width, tracker, wrapped, current, current_len)
    else
      total = current_len + token_len

      cond do
        total > width and current_len > 0 ->
          line_to_wrap = trim_end(IO.iodata_to_binary(Enum.reverse(current)))

          {line_to_wrap, tracker} =
            if is_ws do
              {line_to_wrap <> extract_ansi_codes(token),
               update_tracker_from_text(token, tracker)}
            else
              {line_to_wrap, tracker}
            end

          reset = AnsiTracker.get_line_end_reset(tracker)
          wrapped = [line_to_wrap <> reset | wrapped]

          {current, current_len, tracker} =
            if is_ws do
              {[AnsiTracker.get_active_codes(tracker)], 0, tracker}
            else
              {[token, AnsiTracker.get_active_codes(tracker)], token_len,
               update_tracker_from_text(token, tracker)}
            end

          wrap_tokens(rest, width, tracker, wrapped, current, current_len)

        is_ws and total > width ->
          tracker = update_tracker_from_text(token, tracker)

          wrap_tokens(
            rest,
            width,
            tracker,
            wrapped,
            [
              extract_ansi_codes(token) | current
            ],
            current_len
          )

        true ->
          tracker = update_tracker_from_text(token, tracker)

          wrap_tokens(
            rest,
            width,
            tracker,
            wrapped,
            [token | current],
            current_len + token_len
          )
      end
    end
  end

  defp push_broken([], wrapped), do: {wrapped, []}

  defp push_broken([last], wrapped), do: {wrapped, [last]}

  defp push_broken([l | rest], wrapped), do: push_broken(rest, [l | wrapped])

  def wrap_text_with_ansi(text, width) do
    if text == "" do
      [""]
    else
      {result, _tracker} =
        Enum.reduce(
          split_lines(text),
          {[], AnsiTracker.create()},
          fn input_line, {result, tracker} ->
            prefix =
              if result != [] do
                AnsiTracker.get_active_codes(tracker)
              else
                ""
              end

            wrapped = wrap_single_line(prefix <> input_line, width)
            tracker = update_tracker_from_text(input_line, tracker)
            {result ++ wrapped, tracker}
          end
        )

      case result do
        [] -> [""]
        ls -> ls
      end
    end
  end

  def truncate_fragment_to_width(text, max_width) do
    cond do
      max_width <= 0 or text == "" ->
        {"", 0}

      is_printable_ascii(text) ->
        clipped = binary_part(text, 0, min(byte_size(text), max_width))
        {clipped, byte_size(clipped)}

      true ->
        has_ansi = String.contains?(text, "\e")
        has_tabs = String.contains?(text, "\t")

        if not has_ansi and not has_tabs do
          {buf, width, _stop} =
            Enum.reduce(graphemes(text), {[], 0, false}, fn g,
                                                            {buf, width, stop} ->
              if stop do
                {buf, width, stop}
              else
                w = cluster_width(g)

                if width + w > max_width do
                  {buf, width, true}
                else
                  {[g | buf], width + w, false}
                end
              end
            end)

          {IO.iodata_to_binary(Enum.reverse(buf)), width}
        else
          truncate_fragment_complex(text, max_width, [], [], 0, 0)
        end
    end
  end

  defp truncate_fragment_complex(text, max_width, result, pending, width, i) do
    n = byte_size(text)

    if i >= n do
      {IO.iodata_to_binary(Enum.reverse(result)), width}
    else
      len = ansi_code_length(text, i)

      if len > 0 do
        truncate_fragment_complex(
          text,
          max_width,
          result,
          [binary_part(text, i, len) | pending],
          width,
          i + len
        )
      else
        if :binary.at(text, i) == 0x09 do
          if width + 3 > max_width do
            {IO.iodata_to_binary(Enum.reverse(result)), width}
          else
            pending_bin = IO.iodata_to_binary(Enum.reverse(pending))

            truncate_fragment_complex(
              text,
              max_width,
              [?\t, pending_bin | result],
              [],
              width + 3,
              i + 1
            )
          end
        else
          {end_, portion} = tab_terminated_chunk(text, i, n)

          {result, pending, width, stop} =
            Enum.reduce(
              graphemes(portion),
              {result, pending, width, false},
              fn g, {result, pending, width, stop} ->
                if stop do
                  {result, pending, width, stop}
                else
                  w = cluster_width(g)

                  if width + w > max_width do
                    {result, pending, width, true}
                  else
                    pending_bin = IO.iodata_to_binary(Enum.reverse(pending))
                    {[g, pending_bin | result], [], width + w, false}
                  end
                end
              end
            )

          if stop do
            {IO.iodata_to_binary(Enum.reverse(result)), width}
          else
            truncate_fragment_complex(
              text,
              max_width,
              result,
              pending,
              width,
              end_
            )
          end
        end
      end
    end
  end

  defp tab_terminated_chunk(text, i, n) do
    tab_chunk(text, i, n, i)
  end

  defp tab_chunk(text, end_, n, start) do
    if end_ < n and :binary.at(text, end_) != 0x09 and
         ansi_code_length(text, end_) == 0 do
      tab_chunk(text, end_ + 1, n, start)
    else
      {end_, binary_part(text, start, end_ - start)}
    end
  end

  defp finalize_truncated_result(
         prefix,
         prefix_width,
         ellipsis,
         ellipsis_width,
         max_width,
         pad
       ) do
    reset = "\e[0m"
    visible = prefix_width + ellipsis_width

    result =
      if ellipsis == "" do
        prefix <> reset
      else
        prefix <> reset <> ellipsis <> reset
      end

    if pad do
      result <> String.duplicate(" ", max(0, max_width - visible))
    else
      result
    end
  end

  def truncate_to_width(text, max_width, opts \\ []) do
    ellipsis = Keyword.get(opts, :ellipsis, "...")
    pad = Keyword.get(opts, :pad, false)

    cond do
      max_width <= 0 ->
        ""

      text == "" ->
        if pad, do: String.duplicate(" ", max_width), else: ""

      true ->
        ellipsis_width = visible_width(ellipsis)

        if ellipsis_width >= max_width do
          text_width = visible_width(text)

          if text_width <= max_width do
            if pad,
              do: text <> String.duplicate(" ", max_width - text_width),
              else: text
          else
            {clipped, clipped_width} =
              truncate_fragment_to_width(ellipsis, max_width)

            if clipped_width == 0 do
              if pad, do: String.duplicate(" ", max_width), else: ""
            else
              finalize_truncated_result(
                "",
                0,
                clipped,
                clipped_width,
                max_width,
                pad
              )
            end
          end
        else
          if is_printable_ascii(text) do
            if byte_size(text) <= max_width do
              if pad,
                do: text <> String.duplicate(" ", max_width - byte_size(text)),
                else: text
            else
              target = max_width - ellipsis_width

              finalize_truncated_result(
                binary_part(text, 0, target),
                target,
                ellipsis,
                ellipsis_width,
                max_width,
                pad
              )
            end
          else
            truncate_to_width_complex(
              text,
              max_width,
              ellipsis,
              ellipsis_width,
              pad
            )
          end
        end
    end
  end

  defp truncate_to_width_complex(text, max_width, ellipsis, ellipsis_width, pad) do
    target_width = max_width - ellipsis_width
    has_ansi = String.contains?(text, "\e")
    has_tabs = String.contains?(text, "\t")

    {kept, kept_width, visible_so_far, overflowed, exhausted_input} =
      if not has_ansi and not has_tabs do
        {kept, _contiguous, kept_width, visible, overflowed} =
          Enum.reduce(
            graphemes(text),
            {[], true, 0, 0, false},
            fn g, {kept, contiguous, kept_width, visible, overflowed} ->
              if overflowed do
                {kept, contiguous, kept_width, visible, overflowed}
              else
                w = cluster_width(g)

                {kept, contiguous, kept_width} =
                  if contiguous and kept_width + w <= target_width do
                    {[g | kept], true, kept_width + w}
                  else
                    {kept, false, kept_width}
                  end

                visible = visible + w
                {kept, contiguous, kept_width, visible, visible > max_width}
              end
            end
          )

        {kept, kept_width, visible, overflowed, not overflowed}
      else
        n = byte_size(text)

        {kept, _pending, _contiguous, kept_width, visible, overflowed, i} =
          trunc_complex_walk(
            text,
            n,
            target_width,
            max_width,
            [],
            [],
            true,
            0,
            0,
            0,
            false
          )

        {kept, kept_width, visible, overflowed, not overflowed and i >= n}
      end

    if not overflowed and exhausted_input do
      if pad do
        text <> String.duplicate(" ", max(0, max_width - visible_so_far))
      else
        text
      end
    else
      finalize_truncated_result(
        IO.iodata_to_binary(Enum.reverse(kept)),
        kept_width,
        ellipsis,
        ellipsis_width,
        max_width,
        pad
      )
    end
  end

  defp trunc_complex_walk(
         text,
         n,
         target_width,
         max_width,
         kept,
         pending,
         contiguous,
         kept_width,
         visible,
         i,
         stop
       ) do
    if stop or i >= n do
      {kept, pending, contiguous, kept_width, visible, visible > max_width, i}
    else
      len = ansi_code_length(text, i)

      if len > 0 do
        trunc_complex_walk(
          text,
          n,
          target_width,
          max_width,
          kept,
          [binary_part(text, i, len) | pending],
          contiguous,
          kept_width,
          visible,
          i + len,
          stop
        )
      else
        if :binary.at(text, i) == 0x09 do
          {kept, pending, contiguous, kept_width} =
            if contiguous and kept_width + 3 <= target_width do
              {[?\t, IO.iodata_to_binary(Enum.reverse(pending)) | kept], [],
               true, kept_width + 3}
            else
              {kept, [], false, kept_width}
            end

          visible = visible + 3

          if visible > max_width do
            {kept, pending, contiguous, kept_width, visible, true, i}
          else
            trunc_complex_walk(
              text,
              n,
              target_width,
              max_width,
              kept,
              pending,
              contiguous,
              kept_width,
              visible,
              i + 1,
              false
            )
          end
        else
          {end_, portion} = tab_terminated_chunk(text, i, n)

          {kept, pending, contiguous, kept_width, visible, stop} =
            Enum.reduce(
              graphemes(portion),
              {kept, pending, contiguous, kept_width, visible, stop},
              fn g, {kept, pending, contiguous, kept_width, visible, stop} ->
                if stop do
                  {kept, pending, contiguous, kept_width, visible, stop}
                else
                  w = cluster_width(g)

                  {kept, pending, contiguous, kept_width} =
                    if contiguous and kept_width + w <= target_width do
                      {[g, IO.iodata_to_binary(Enum.reverse(pending)) | kept],
                       [], true, kept_width + w}
                    else
                      {kept, [], false, kept_width}
                    end

                  visible = visible + w

                  {kept, pending, contiguous, kept_width, visible,
                   visible > max_width}
                end
              end
            )

          trunc_complex_walk(
            text,
            n,
            target_width,
            max_width,
            kept,
            pending,
            contiguous,
            kept_width,
            visible,
            end_,
            stop
          )
        end
      end
    end
  end

  def apply_background_to_line(line, width, bg_fn) do
    visible = visible_width(line)
    padding = max(0, width - visible)
    bg_fn.(line <> String.duplicate(" ", padding))
  end

  def normalize_terminal_output(s) do
    normalize_output(s, [])
    |> Enum.reverse()
    |> IO.iodata_to_binary()
  end

  defp normalize_output(<<>>, acc), do: acc

  defp normalize_output(<<cp::utf8, rest::binary>>, acc) do
    acc =
      case cp do
        0x0E33 -> ["\u{0E4D}\u{0E31}" | acc]
        0x0EB3 -> ["\u{0ECD}\u{0EB2}" | acc]
        0x09 -> ["   " | acc]
        _ -> [<<cp::utf8>> | acc]
      end

    normalize_output(rest, acc)
  end

  defp normalize_output(<<b, rest::binary>>, acc) do
    normalize_output(rest, [<<b>> | acc])
  end

  def slice_with_width(line, start_col, length, strict) do
    if length <= 0 do
      {"", 0}
    else
      end_col = start_col + length
      n = byte_size(line)

      {result, _pending, result_width, _current_col, _stop, _i} =
        slice_walk(line, n, start_col, end_col, strict, [], [], 0, 0, 0, false)

      {IO.iodata_to_binary(Enum.reverse(result)), result_width}
    end
  end

  defp slice_walk(
         line,
         n,
         start_col,
         end_col,
         strict,
         result,
         pending,
         result_width,
         current_col,
         i,
         stop
       ) do
    if stop or i >= n do
      {result, pending, result_width, current_col, stop, i}
    else
      len = ansi_code_length(line, i)

      if len > 0 do
        code = binary_part(line, i, len)

        {result, pending} =
          if current_col >= start_col and current_col < end_col do
            {[code, IO.iodata_to_binary(Enum.reverse(pending)) | result], []}
          else
            if current_col < start_col and not String.starts_with?(code, "\e_") do
              {result, [code | pending]}
            else
              {result, pending}
            end
          end

        slice_walk(
          line,
          n,
          start_col,
          end_col,
          strict,
          result,
          pending,
          result_width,
          current_col,
          i + len,
          stop
        )
      else
        {end_, text} = plain_chunk(line, i, n)

        if is_printable_ascii(text) do
          from = max(0, start_col - current_col)
          to_col = min(byte_size(text), end_col - current_col)

          {result, pending, result_width} =
            if to_col > from do
              part = binary_part(text, from, to_col - from)

              {[part, IO.iodata_to_binary(Enum.reverse(pending)) | result], [],
               result_width + (to_col - from)}
            else
              {result, pending, result_width}
            end

          current_col = current_col + byte_size(text)

          if current_col >= end_col do
            {result, pending, result_width, current_col, true, end_}
          else
            slice_walk(
              line,
              n,
              start_col,
              end_col,
              strict,
              result,
              pending,
              result_width,
              current_col,
              end_,
              false
            )
          end
        else
          {result, result_width, current_col, pending, stop} =
            Enum.reduce(
              graphemes(text),
              {result, result_width, current_col, pending, stop},
              fn g, {result, result_width, current_col, pending, stop} ->
                if stop do
                  {result, result_width, current_col, pending, stop}
                else
                  w = cluster_width(g)
                  in_range = current_col >= start_col and current_col < end_col
                  fits = not strict or current_col + w <= end_col

                  {result, result_width, pending} =
                    if in_range and fits do
                      {[g, IO.iodata_to_binary(Enum.reverse(pending)) | result],
                       result_width + w, []}
                    else
                      {result, result_width, pending}
                    end

                  current_col = current_col + w

                  {result, result_width, current_col, pending,
                   current_col >= end_col}
                end
              end
            )

          stop = stop or current_col >= end_col

          slice_walk(
            line,
            n,
            start_col,
            end_col,
            strict,
            result,
            pending,
            result_width,
            current_col,
            end_,
            stop
          )
        end
      end
    end
  end

  def slice_by_column(line, start_col, length, strict) do
    {slice, _width} = slice_with_width(line, start_col, length, strict)
    slice
  end
end
