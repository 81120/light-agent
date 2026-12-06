defmodule AgentTui.WordNavigation do
  alias AgentTui.Utils

  @word_like_regex ~r/[\p{L}\p{N}]/

  def is_word_like_segment(segment), do: Regex.match?(@word_like_regex, segment)

  def last_punctuation_index(segment), do: last_punct_loop(segment, 0, nil)

  defp last_punct_loop(<<b, rest::binary>>, i, best) do
    best = if Utils.is_punctuation_char(<<b>>), do: i, else: best
    last_punct_loop(rest, i + 1, best)
  end

  defp last_punct_loop(<<>>, _i, best), do: best

  def first_punctuation_index(segment), do: first_punct_loop(segment, 0)

  defp first_punct_loop(<<b, rest::binary>>, i) do
    if Utils.is_punctuation_char(<<b>>),
      do: i,
      else: first_punct_loop(rest, i + 1)
  end

  defp first_punct_loop(<<>>, _i), do: nil

  def find_word_backward(_text, cursor) when cursor <= 0, do: 0

  def find_word_backward(text, cursor) do
    before_cursor = binary_part(text, 0, cursor)
    segments = Utils.words(before_cursor) |> Enum.reverse()

    {new_cursor, segments} =
      skip_while_back(segments, cursor, &Utils.is_whitespace_char/1)

    case segments do
      [] ->
        new_cursor

      [last | _] ->
        if is_word_like_segment(last) do
          case last_punctuation_index(last) do
            nil -> new_cursor - byte_size(last)
            i -> new_cursor - (byte_size(last) - (i + 1))
          end
        else
          {new_cursor, _} =
            skip_while_back(segments, new_cursor, fn s ->
              not is_word_like_segment(s) and not Utils.is_whitespace_char(s)
            end)

          new_cursor
        end
    end
  end

  def find_word_forward(text, cursor) do
    n = byte_size(text)

    if cursor >= n do
      n
    else
      after_cursor = binary_part(text, cursor, n - cursor)
      segments = Utils.words(after_cursor)

      {new_cursor, segments} =
        skip_while_fwd(segments, cursor, &Utils.is_whitespace_char/1)

      case segments do
        [] ->
          new_cursor

        [next | _] ->
          if is_word_like_segment(next) do
            case first_punctuation_index(next) do
              nil -> new_cursor + byte_size(next)
              i -> new_cursor + i
            end
          else
            {new_cursor, _} =
              skip_while_fwd(segments, new_cursor, fn s ->
                not is_word_like_segment(s) and not Utils.is_whitespace_char(s)
              end)

            new_cursor
          end
      end
    end
  end

  defp skip_while_back([s | rest], cursor, pred) do
    if pred.(s),
      do: skip_while_back(rest, cursor - byte_size(s), pred),
      else: {cursor, [s | rest]}
  end

  defp skip_while_back([], cursor, _pred), do: {cursor, []}

  defp skip_while_fwd([s | rest], cursor, pred) do
    if pred.(s),
      do: skip_while_fwd(rest, cursor + byte_size(s), pred),
      else: {cursor, [s | rest]}
  end

  defp skip_while_fwd([], cursor, _pred), do: {cursor, []}
end
