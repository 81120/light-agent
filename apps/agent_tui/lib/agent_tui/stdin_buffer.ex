defmodule AgentTui.StdinBuffer do
  @esc "\e"

  defstruct buffer: "",
            paste_mode: false,
            paste_buffer: "",
            on_data: nil,
            on_paste: nil

  def default_sequence_timeout_ms, do: 50
  def default_escape_timeout_ms, do: 10

  def bracketed_paste_start, do: "\e[200~"
  def bracketed_paste_end, do: "\e[201~"

  def is_control_string(data) do
    String.starts_with?(data, "\e]") or String.starts_with?(data, "\eP") or
      String.starts_with?(data, "\e_")
  end

  defp is_all_digits(s) do
    s != "" and String.match?(s, ~r/^[0-9]+$/)
  end

  defp is_sgr_mouse_payload(payload) do
    n = byte_size(payload)

    n >= 2 and :binary.at(payload, n - 1) in [?M, ?m] and
      (
        inner = binary_part(payload, 1, n - 2)
        parts = :binary.split(inner, ";", [:global])
        length(parts) == 3 and Enum.all?(parts, &is_all_digits/1)
      )
  end

  def is_complete_sequence(data) do
    cond do
      not String.starts_with?(data, @esc) ->
        :not_escape

      byte_size(data) == 1 ->
        :incomplete

      true ->
        case :binary.at(data, 1) do
          ?[ ->
            if byte_size(data) >= 3 and :binary.at(data, 2) == ?M do
              if byte_size(data) >= 6, do: :complete, else: :incomplete
            else
              is_complete_csi_sequence(data)
            end

          ?] ->
            is_complete_osc_sequence(data)

          c when c in [?P, ?_] ->
            if String.ends_with?(data, "\e\\"), do: :complete, else: :incomplete

          ?O ->
            if byte_size(data) >= 3, do: :complete, else: :incomplete

          _ ->
            :complete
        end
    end
  end

  defp is_complete_csi_sequence(data) do
    n = byte_size(data)

    if n < 3 do
      :incomplete
    else
      last_code = :binary.at(data, n - 1)

      if last_code >= 0x40 and last_code <= 0x7E do
        if :binary.at(data, 2) == ?< do
          payload = binary_part(data, 2, n - 2)

          if is_sgr_mouse_payload(payload), do: :complete, else: :incomplete
        else
          :complete
        end
      else
        :incomplete
      end
    end
  end

  defp is_complete_osc_sequence(data) do
    if String.ends_with?(data, "\e\\") or String.ends_with?(data, "\a") do
      :complete
    else
      :incomplete
    end
  end

  def extract_complete_sequences(buffer) do
    {sequences, _pos, remainder} = extract_loop(buffer, 0, [])
    {Enum.reverse(sequences), remainder}
  end

  defp extract_loop(buffer, pos, acc) do
    n = byte_size(buffer)

    cond do
      pos >= n ->
        {acc, pos, ""}

      :binary.at(buffer, pos) != 0x1B ->
        char_len = utf8_decode_length(buffer, pos)

        extract_loop(buffer, pos + char_len, [
          binary_part(buffer, pos, char_len) | acc
        ])

      true ->
        scan(buffer, pos, n - pos, 1, acc)
    end
  end

  defp scan(buffer, pos, rem_len, seq_end, acc) do
    if seq_end > rem_len do
      {acc, pos, binary_part(buffer, pos, rem_len)}
    else
      candidate = binary_part(buffer, pos, seq_end)

      case is_complete_sequence(candidate) do
        :complete ->
          if seq_end == 2 and :binary.at(buffer, pos + 1) == 0x1B and
               seq_end < rem_len and
               :binary.at(buffer, pos + 2) in [?[, ?], ?O, ?P, ?_] do
            extract_loop(buffer, pos + 1, [<<0x1B>> | acc])
          else
            extract_loop(buffer, pos + seq_end, [candidate | acc])
          end

        :incomplete ->
          scan(buffer, pos, rem_len, seq_end + 1, acc)

        :not_escape ->
          extract_loop(buffer, pos + seq_end, [candidate | acc])
      end
    end
  end

  defp utf8_decode_length(bin, pos) do
    case bin do
      <<_::binary-size(^pos), b, _::binary>> when b >= 0xC0 and b <= 0xDF -> 2
      <<_::binary-size(^pos), b, _::binary>> when b >= 0xE0 and b <= 0xEF -> 3
      <<_::binary-size(^pos), b, _::binary>> when b >= 0xF0 and b <= 0xF7 -> 4
      _ -> 1
    end
  end

  defp find_substring(s, needle, from) do
    case :binary.match(s, needle, scope: {from, byte_size(s) - from}) do
      {pos, _len} -> {:ok, pos}
      :nomatch -> :error
    end
  end

  def create(on_data, on_paste) do
    %__MODULE__{on_data: on_data, on_paste: on_paste}
  end

  def process(t, data) do
    str =
      if byte_size(data) == 1 and :binary.at(data, 0) > 127 do
        <<0x1B, :binary.at(data, 0) - 128>>
      else
        data
      end

    if str == "" and t.buffer == "" do
      t.on_data.("")
      t
    else
      t = %{t | buffer: t.buffer <> str}

      if t.paste_mode do
        t = %{t | paste_buffer: t.paste_buffer <> t.buffer, buffer: ""}
        finish_paste(t)
      else
        case find_substring(t.buffer, bracketed_paste_start(), 0) do
          {:ok, start_index} ->
            if start_index > 0 do
              before_paste = binary_part(t.buffer, 0, start_index)
              {sequences, _} = extract_complete_sequences(before_paste)
              Enum.each(sequences, &t.on_data.(&1))
            end

            after_ = start_index + byte_size(bracketed_paste_start())
            buffer = binary_part(t.buffer, after_, byte_size(t.buffer) - after_)

            finish_paste(%{
              t
              | buffer: "",
                paste_mode: true,
                paste_buffer: buffer
            })

          :error ->
            {sequences, remainder} = extract_complete_sequences(t.buffer)
            t = %{t | buffer: remainder}
            Enum.each(sequences, &t.on_data.(&1))
            t
        end
      end
    end
  end

  defp finish_paste(t) do
    case find_substring(t.paste_buffer, bracketed_paste_end(), 0) do
      {:ok, end_index} ->
        end_len = byte_size(bracketed_paste_end())
        pasted = binary_part(t.paste_buffer, 0, end_index)

        remaining =
          binary_part(
            t.paste_buffer,
            end_index + end_len,
            byte_size(t.paste_buffer) - end_index - end_len
          )

        t = %{t | paste_mode: false, paste_buffer: ""}
        t.on_paste.(pasted)

        if remaining != "" do
          process(t, remaining)
        else
          t
        end

      :error ->
        t
    end
  end

  def flush(t) do
    if t.buffer == "" do
      t
    else
      flushed = t.buffer
      t = %{t | buffer: ""}

      if byte_size(flushed) > 2 and is_control_string(flushed) do
        t.on_data.(binary_part(flushed, 0, 2))
        process(t, binary_part(flushed, 2, byte_size(flushed) - 2))
      else
        t.on_data.(flushed)
        t
      end
    end
  end

  def pending(t) do
    cond do
      t.buffer == "" -> :none
      t.buffer == @esc -> :escape
      true -> :sequence
    end
  end

  def has_pending(t), do: t.buffer != ""
  def is_pending_escape(t), do: t.buffer == @esc

  def clear(t) do
    %{t | buffer: "", paste_mode: false, paste_buffer: ""}
  end

  def get_buffer(t), do: t.buffer
end
