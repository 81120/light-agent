defmodule Qwen.Tokenizer do
  @moduledoc """
  Qwen BPE tokenizer (byte-level, GPT-2 style).

  Faithful Elixir port of the OCaml `pi` tokenizer: NFC
  normalization, a pretokenizer machine emulating the Qwen HF regex
  (contractions, letters with optional prefix, single digits,
  punctuation runs, whitespace handling), BPE merges ranked by the
  `tokenizer.json` merge list, and added-token (special token)
  splitting.
  """

  defstruct [
    :vocab,
    :merges,
    :added,
    :added_sorted,
    :eos_id,
    :id_to_token,
    :id_to_added
  ]

  @type t :: %__MODULE__{
          vocab: %{optional(String.t()) => non_neg_integer()},
          merges: %{optional(String.t()) => non_neg_integer()},
          added: %{optional(String.t()) => non_neg_integer()},
          added_sorted: [String.t()],
          eos_id: non_neg_integer(),
          id_to_token: %{optional(non_neg_integer()) => String.t()},
          id_to_added: %{optional(non_neg_integer()) => String.t()}
        }

  @byte_to_uchar (
                   {list, _} =
                     Enum.reduce(0..255, {[], 0}, fn
                       b, {acc, n}
                       when (b >= 33 and b <= 126) or (b >= 161 and b <= 172) or
                              (b >= 174 and b <= 255) ->
                         {[b | acc], n}

                       _b, {acc, n} ->
                         {[256 + n | acc], n + 1}
                     end)

                   list |> Enum.reverse() |> List.to_tuple()
                 )

  @uchar_to_byte Map.new(
                   Enum.with_index(Tuple.to_list(@byte_to_uchar), &{&1, &2})
                 )

  @letter ~r/\A\p{L}\z/u
  @number ~r/\A\p{N}\z/u
  @ws ~r/\A\s\z/u

  @spec nfc(String.t()) :: String.t()
  def nfc(s), do: String.normalize(s, :nfc)

  defp letter?(cp) when cp >= ?A and cp <= ?Z, do: true
  defp letter?(cp) when cp >= ?a and cp <= ?z, do: true
  defp letter?(cp) when cp < 0x80, do: false
  defp letter?(cp), do: Regex.match?(@letter, <<cp::utf8>>)

  defp number?(cp) when cp >= ?0 and cp <= ?9, do: true
  defp number?(cp) when cp < 0x80, do: false
  defp number?(cp), do: Regex.match?(@number, <<cp::utf8>>)

  defp ws?(cp) when cp >= 0x09 and cp <= 0x0D, do: true
  defp ws?(cp) when cp == 0x20, do: true
  defp ws?(cp) when cp < 0x80, do: false
  defp ws?(cp), do: Regex.match?(@ws, <<cp::utf8>>)

  defp cr_or_lf?(cp), do: cp == 0x0D or cp == 0x0A

  @doc """
  Encodes `text` to token ids, applying NFC, pretokenization, BPE
  merges, and added-token splitting first. Appends the EOS token
  unless `add_eos: false`; truncates to `max_length` ids.
  """
  @spec encode(t(), String.t(), keyword()) :: [non_neg_integer()]
  def encode(t, text, opts \\ []) do
    add_eos = Keyword.get(opts, :add_eos, true)
    max_length = Keyword.get(opts, :max_length, :infinity)

    ids =
      text
      |> split_added(t)
      |> Enum.flat_map(fn {chunk, special} ->
        if special,
          do: [Map.fetch!(t.added, chunk)],
          else: encode_normal(t, chunk)
      end)

    ids = if add_eos, do: ids ++ [t.eos_id], else: ids

    if max_length != :infinity and length(ids) > max_length do
      Enum.take(ids, max_length)
    else
      ids
    end
  end

  @spec decode(t(), [non_neg_integer()]) :: String.t()
  def decode(t, ids), do: Enum.map_join(ids, &decode_token(t, &1))

  @doc """
  Looks up the id of a byte-level token in the vocab.
  """
  @spec token_id(t(), String.t()) ::
          {:ok, non_neg_integer()} | :error
  def token_id(t, token), do: Map.fetch(t.vocab, token)

  @doc """
  Splits `s` into pretokens according to the Qwen pretokenizer
  rules. Does not apply NFC.
  """
  @spec pretokenize(String.t()) :: [String.t()]
  def pretokenize(s) do
    chars = s |> String.to_charlist() |> List.to_tuple()
    do_pretokenize(chars, 0, tuple_size(chars), [])
  end

  @doc """
  Maps the bytes of `s` through the GPT-2 byte-to-unicode table.
  """
  @spec byte_level(String.t()) :: String.t()
  def byte_level(s) do
    for <<b <- s>>, into: "", do: <<elem(@byte_to_uchar, b)::utf8>>
  end

  @doc """
  Reverses `byte_level/1`, passing unmapped codepoints through.
  """
  @spec byte_level_decode(String.t()) :: String.t()
  def byte_level_decode(s) do
    for <<cp::utf8 <- s>>, into: "" do
      case Map.fetch(@uchar_to_byte, cp) do
        {:ok, b} -> <<b>>
        :error -> <<cp::utf8>>
      end
    end
  end

  @doc """
  Builds a tokenizer from an explicit vocab, merge list, and
  added-token list.
  """
  @spec make(
          [{String.t(), non_neg_integer()}],
          [{String.t(), String.t()}],
          [{String.t(), non_neg_integer()}],
          non_neg_integer()
        ) :: t()
  def make(vocab, merges, added, eos_id) do
    %__MODULE__{
      vocab: Map.new(vocab),
      merges:
        Map.new(Enum.with_index(merges), fn {{a, b}, rank} ->
          {a <> "\0" <> b, rank}
        end),
      added: Map.new(added),
      added_sorted:
        added
        |> Enum.map(fn {tok, _id} -> tok end)
        |> Enum.sort_by(&byte_size/1, :desc),
      eos_id: eos_id,
      id_to_token: Map.new(vocab, fn {tok, id} -> {id, tok} end),
      id_to_added: Map.new(added, fn {tok, id} -> {id, tok} end)
    }
  end

  @doc """
  Loads a Qwen `tokenizer.json`.
  """
  @spec load(String.t()) :: t()
  def load(path) do
    json = path |> File.read!() |> Jason.decode!()
    model = Map.get(json, "model", %{})

    vocab =
      model
      |> Map.get("vocab", %{})
      |> Enum.to_list()

    merges =
      model
      |> Map.get("merges", [])
      |> Enum.flat_map(fn
        [a, b] when is_binary(a) and is_binary(b) ->
          [{a, b}]

        s when is_binary(s) ->
          case String.split(s, " ") do
            [a, b] -> [{a, b}]
            _ -> []
          end

        _ ->
          []
      end)

    added =
      json
      |> Map.get("added_tokens", [])
      |> Enum.flat_map(fn item ->
        case {Map.get(item, "content"), Map.get(item, "id")} do
          {c, i} when is_binary(c) and is_integer(i) -> [{c, i}]
          _ -> []
        end
      end)

    eos_id =
      Enum.find_value(added, 151_643, fn {_c, i} -> if i == 151_643, do: i end)

    make(vocab, merges, added, eos_id)
  end

  defp encode_normal(t, s) do
    s
    |> nfc()
    |> pretokenize()
    |> Enum.flat_map(fn pretok ->
      pretok
      |> byte_level()
      |> String.codepoints()
      |> then(&bpe(t, &1))
      |> Enum.flat_map(fn p ->
        case Map.fetch(t.vocab, p) do
          {:ok, id} -> [id]
          :error -> []
        end
      end)
    end)
  end

  defp decode_token(t, id) do
    cond do
      added = Map.get(t.id_to_added, id) -> added
      tok = Map.get(t.id_to_token, id) -> byte_level_decode(tok)
      true -> ""
    end
  end

  defp do_pretokenize(chars, i, n, acc) when i < n do
    len = pretoken_len(chars, i, n)
    tok = chars_to_binary(chars, i, len)
    do_pretokenize(chars, i + len, n, [tok | acc])
  end

  defp do_pretokenize(_chars, _i, _n, acc), do: Enum.reverse(acc)

  defp chars_to_binary(chars, i, len) do
    for k <- i..(i + len - 1), into: "", do: <<elem(chars, k)::utf8>>
  end

  defp pretoken_len(chars, i, n) do
    x = elem(chars, i)

    [
      contraction(chars, i, n, x),
      letters_with_optional_prefix(chars, i, n, x),
      if(number?(x), do: 1, else: nil),
      punct_run(chars, i, n, x),
      ws_newline_run(chars, i, n),
      ws_not_followed_by_nonspace(chars, i, n, x),
      if(ws?(x), do: ws_run_end(chars, i, n) - i, else: nil)
    ]
    |> Enum.find(&(&1 != nil))
    |> case do
      nil -> 1
      len -> len
    end
  end

  defp lower_ascii(c) when c >= ?A and c <= ?Z, do: c + 32
  defp lower_ascii(c) when c >= ?a and c <= ?z, do: c
  defp lower_ascii(_c), do: 0

  defp contraction(chars, i, n, x) do
    if x == 0x27 and i + 1 < n do
      c1 = lower_ascii(elem(chars, i + 1))
      two? = c1 in ~c"stmd"
      c2 = if i + 2 < n, do: lower_ascii(elem(chars, i + 2)), else: 0
      three? = i + 2 < n and {c1, c2} in [{?r, ?e}, {?v, ?e}, {?l, ?l}]

      cond do
        two? -> 2
        three? -> 3
        true -> nil
      end
    end
  end

  defp letters_with_optional_prefix(chars, i, n, x) do
    has_prefix? = not letter?(x) and x != 0x0D and x != 0x0A and not number?(x)
    start = if has_prefix? and i + 1 < n, do: i + 1, else: i

    cond do
      not has_prefix? and letter?(x) ->
        letters_end(chars, start, n) - i

      has_prefix? and letter?(elem(chars, start)) ->
        letters_end(chars, start, n) - i

      true ->
        nil
    end
  end

  defp letters_end(chars, j, n) do
    if j < n and letter?(elem(chars, j)) do
      letters_end(chars, j + 1, n)
    else
      j
    end
  end

  defp punct_run(chars, i, n, x) do
    j = if x == 0x20, do: i + 1, else: i
    k = non_special_end(chars, j, n)

    if k > j do
      crlf_end(chars, k, n) - i
    end
  end

  defp non_special_end(chars, k, n) do
    if k < n and not ws?(elem(chars, k)) and not letter?(elem(chars, k)) and
         not number?(elem(chars, k)) do
      non_special_end(chars, k + 1, n)
    else
      k
    end
  end

  defp crlf_end(chars, e, n) do
    if e < n and cr_or_lf?(elem(chars, e)) do
      crlf_end(chars, e + 1, n)
    else
      e
    end
  end

  defp ws_newline_run(chars, i, n) do
    k = ws_run_end(chars, i, n)
    last = last_crlf(chars, i, k, -1)
    if last >= 0, do: last + 1 - i
  end

  defp last_crlf(chars, m, k, last) do
    if m < k do
      last = if cr_or_lf?(elem(chars, m)), do: m, else: last
      last_crlf(chars, m + 1, k, last)
    else
      last
    end
  end

  defp ws_run_end(chars, k, n) do
    if k < n and ws?(elem(chars, k)) do
      ws_run_end(chars, k + 1, n)
    else
      k
    end
  end

  defp ws_not_followed_by_nonspace(chars, i, n, x) do
    if ws?(x) do
      k = ws_run_end(chars, i, n)

      cond do
        k >= n -> k - i
        k - i >= 2 -> k - 1 - i
        true -> nil
      end
    end
  end

  defp starts_with(text, pos, tok) do
    lt = byte_size(tok)
    pos + lt <= byte_size(text) and binary_part(text, pos, lt) == tok
  end

  defp split_added(text, t) do
    do_split_added(text, t, 0, byte_size(text), [], [])
  end

  defp do_split_added(text, t, i, n, buf, acc) when i < n do
    case Enum.find(t.added_sorted, &starts_with(text, i, &1)) do
      tok when is_binary(tok) ->
        do_split_added(text, t, i + byte_size(tok), n, [], [
          {tok, true} | flush(buf, acc)
        ])

      nil ->
        <<c::utf8, _::binary>> = binary_part(text, i, n - i)

        do_split_added(
          text,
          t,
          i + byte_size(<<c::utf8>>),
          n,
          [<<c::utf8>> | buf],
          acc
        )
    end
  end

  defp do_split_added(_text, _t, _i, _n, buf, acc),
    do: flush(buf, acc) |> Enum.reverse()

  defp flush([], acc), do: acc

  defp flush(buf, acc),
    do: [{IO.iodata_to_binary(Enum.reverse(buf)), false} | acc]

  defp bpe(t, parts) do
    case best_merge(t, parts) do
      {first, second} ->
        parts
        |> merge_all(first, second, first <> second, [])
        |> then(&bpe(t, &1))

      nil ->
        parts
    end
  end

  defp best_merge(_t, []), do: nil
  defp best_merge(_t, [_]), do: nil

  defp best_merge(t, parts) do
    parts
    |> Enum.chunk_every(2, 1, :discard)
    |> Enum.reduce(nil, fn [a, b], best ->
      case Map.fetch(t.merges, a <> "\0" <> b) do
        {:ok, rank} ->
          case best do
            {br, _, _} when rank < br -> {rank, a, b}
            nil -> {rank, a, b}
            _ -> best
          end

        :error ->
          best
      end
    end)
    |> case do
      {_rank, a, b} -> {a, b}
      nil -> nil
    end
  end

  defp merge_all([], _first, _second, _merged, acc), do: Enum.reverse(acc)

  defp merge_all([x, y | rest], first, second, merged, acc)
       when x === first and y === second do
    merge_all(rest, first, second, merged, [merged | acc])
  end

  defp merge_all([x | rest], first, second, merged, acc) do
    merge_all(rest, first, second, merged, [x | acc])
  end
end
