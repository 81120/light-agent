defmodule AgentTui.Keys do
  import Bitwise

  alias AgentTui.Utils

  defmodule CsiModSequence do
    @enforce_keys [:codepoint, :modifier]
    defstruct [:codepoint, :modifier]
  end

  defmodule ShiftedSymbol do
    @enforce_keys [:ss_codepoint, :ss_modifier]
    defstruct [:ss_codepoint, :ss_modifier]
  end

  defmodule ParsedKeyId do
    @enforce_keys [:pk_key, :pk_ctrl, :pk_shift, :pk_alt, :pk_super]
    defstruct [:pk_key, :pk_ctrl, :pk_shift, :pk_alt, :pk_super]
  end

  alias CsiModSequence
  alias ParsedKeyId
  alias ShiftedSymbol

  @mod_shift 1
  @mod_alt 2
  @mod_ctrl 4
  @mod_super 8
  @lock_mask 64 + 128
  @cp_escape 27
  @cp_tab 9
  @cp_enter 13
  @cp_space 32
  @cp_backspace 127
  @cp_kp_enter 57414
  @cp_up -1
  @cp_down -2
  @cp_right -3
  @cp_left -4
  @cp_delete -10
  @cp_insert -11
  @cp_page_up -12
  @cp_page_down -13
  @cp_home -14
  @cp_end -15
  @cp_f1 -21
  @cp_f2 -22
  @cp_f3 -23
  @cp_f4 -24
  @cp_f5 -25
  @cp_f6 -26
  @cp_f7 -27
  @cp_f8 -28
  @cp_f9 -29
  @cp_f10 -30
  @cp_f11 -31
  @cp_f12 -32
  @symbol_keys "`-=\\[];',./!@#$%^&*()_+|~{}:<>?"
  @shifted_symbol_keys "~!@#$%^&*()_+|{}:<>?"

  defp normalize_shifted_letter_identity_codepoint(codepoint, modifier) do
    effective_modifier = modifier &&& bnot(@lock_mask)

    if (effective_modifier &&& @mod_shift) != 0 and codepoint >= 65 and
         codepoint <= 90 do
      codepoint + 32
    else
      codepoint
    end
  end

  defp get_logical_shifted_symbol_candidate(
         codepoint,
         modifier,
         allowed_symbols
       ) do
    if (modifier &&& @mod_shift) == 0 do
      nil
    else
      if codepoint < 0 or codepoint > 255 do
        nil
      else
        if String.contains?(allowed_symbols, <<codepoint>>) do
          %ShiftedSymbol{
            ss_codepoint: codepoint,
            ss_modifier: modifier &&& bnot(@mod_shift)
          }
        else
          nil
        end
      end
    end
  end

  defp raw_ctrl_char(<<c, _::binary>>)
       when c in ?a..?z or c == ?[ or c == ?\\ or c == ?] or c == ?_,
       do: {:ok, <<c &&& 0x1F>>}

  defp raw_ctrl_char(<<?-, _::binary>>), do: {:ok, <<31>>}
  defp raw_ctrl_char(_), do: :error

  defp is_windows_terminal_session do
    if System.get_env("WT_SESSION") do
      is_nil(System.get_env("SSH_CONNECTION")) and
        is_nil(System.get_env("SSH_CLIENT")) and
        is_nil(System.get_env("SSH_TTY"))
    else
      false
    end
  end

  defp matches_raw_backspace(<<0x7F>>, expected_modifier) do
    expected_modifier == 0
  end

  defp matches_raw_backspace(<<0x08>>, expected_modifier) do
    if is_windows_terminal_session() do
      expected_modifier == @mod_ctrl
    else
      expected_modifier == 0
    end
  end

  defp matches_raw_backspace(_, _), do: false

  defp legacy_key_sequences(key) do
    case key do
      "up" -> ["\e[A", "\eOA"]
      "down" -> ["\e[B", "\eOB"]
      "right" -> ["\e[C", "\eOC"]
      "left" -> ["\e[D", "\eOD"]
      "home" -> ["\e[H", "\eOH", "\e[1~", "\e[7~"]
      "end" -> ["\e[F", "\eOF", "\e[4~", "\e[8~"]
      "insert" -> ["\e[2~"]
      "delete" -> ["\e[3~"]
      "pageUp" -> ["\e[5~", "\e[[5~"]
      "pageDown" -> ["\e[6~", "\e[[6~"]
      "clear" -> ["\e[E", "\eOE"]
      "f1" -> ["\eOP", "\e[11~", "\e[[A"]
      "f2" -> ["\eOQ", "\e[12~", "\e[[B"]
      "f3" -> ["\eOR", "\e[13~", "\e[[C"]
      "f4" -> ["\eOS", "\e[14~", "\e[[D"]
      "f5" -> ["\e[15~", "\e[[E"]
      "f6" -> ["\e[17~"]
      "f7" -> ["\e[18~"]
      "f8" -> ["\e[19~"]
      "f9" -> ["\e[20~"]
      "f10" -> ["\e[21~"]
      "f11" -> ["\e[23~"]
      "f12" -> ["\e[24~"]
      _ -> []
    end
  end

  defp legacy_shift_sequences(key) do
    case key do
      "up" -> ["\e[a"]
      "down" -> ["\e[b"]
      "right" -> ["\e[c"]
      "left" -> ["\e[d"]
      "clear" -> ["\e[e"]
      "insert" -> ["\e[2$"]
      "delete" -> ["\e[3$"]
      "pageUp" -> ["\e[5$"]
      "pageDown" -> ["\e[6$"]
      "home" -> ["\e[7$"]
      "end" -> ["\e[8$"]
      _ -> []
    end
  end

  defp legacy_ctrl_sequences(key) do
    case key do
      "up" -> ["\eOa"]
      "down" -> ["\eOb"]
      "right" -> ["\eOc"]
      "left" -> ["\eOd"]
      "clear" -> ["\eOe"]
      "insert" -> ["\e[2^"]
      "delete" -> ["\e[3^"]
      "pageUp" -> ["\e[5^"]
      "pageDown" -> ["\e[6^"]
      "home" -> ["\e[7^"]
      "end" -> ["\e[8^"]
      _ -> []
    end
  end

  defp matches_legacy_sequence(data, sequences), do: data in sequences

  defp matches_legacy_modifier_sequence(data, key, modifier) do
    cond do
      modifier == @mod_shift ->
        matches_legacy_sequence(data, legacy_shift_sequences(key))

      modifier == @mod_ctrl ->
        matches_legacy_sequence(data, legacy_ctrl_sequences(key))

      true ->
        false
    end
  end

  @legacy_sequence_key_ids [
    {"\eOA", "up"},
    {"\eOB", "down"},
    {"\eOC", "right"},
    {"\eOD", "left"},
    {"\eOH", "home"},
    {"\eOF", "end"},
    {"\e[E", "clear"},
    {"\eOE", "clear"},
    {"\eOe", "ctrl+clear"},
    {"\e[e", "shift+clear"},
    {"\e[2~", "insert"},
    {"\e[2$", "shift+insert"},
    {"\e[2^", "ctrl+insert"},
    {"\e[3$", "shift+delete"},
    {"\e[3^", "ctrl+delete"},
    {"\e[[5~", "pageUp"},
    {"\e[[6~", "pageDown"},
    {"\e[a", "shift+up"},
    {"\e[b", "shift+down"},
    {"\e[c", "shift+right"},
    {"\e[d", "shift+left"},
    {"\eOa", "ctrl+up"},
    {"\eOb", "ctrl+down"},
    {"\eOc", "ctrl+right"},
    {"\eOd", "ctrl+left"},
    {"\e[5$", "shift+pageUp"},
    {"\e[6$", "shift+pageDown"},
    {"\e[7$", "shift+home"},
    {"\e[8$", "shift+end"},
    {"\e[5^", "ctrl+pageUp"},
    {"\e[6^", "ctrl+pageDown"},
    {"\e[7^", "ctrl+home"},
    {"\e[8^", "ctrl+end"},
    {"\eOP", "f1"},
    {"\eOQ", "f2"},
    {"\eOR", "f3"},
    {"\eOS", "f4"},
    {"\e[11~", "f1"},
    {"\e[12~", "f2"},
    {"\e[13~", "f3"},
    {"\e[14~", "f4"},
    {"\e[[A", "f1"},
    {"\e[[B", "f2"},
    {"\e[[C", "f3"},
    {"\e[[D", "f4"},
    {"\e[[E", "f5"},
    {"\e[15~", "f5"},
    {"\e[17~", "f6"},
    {"\e[18~", "f7"},
    {"\e[19~", "f8"},
    {"\e[20~", "f9"},
    {"\e[21~", "f10"},
    {"\e[23~", "f11"},
    {"\e[24~", "f12"},
    {"\eb", "alt+left"},
    {"\ef", "alt+right"},
    {"\ep", "alt+up"},
    {"\en", "alt+down"}
  ]

  defp lookup_legacy_sequence_key_id(data) do
    case List.keyfind(@legacy_sequence_key_ids, data, 0) do
      {^data, key_id} -> key_id
      nil -> nil
    end
  end

  defp parse_digit_run(s, pos) do
    n = byte_size(s)

    if pos < n and :binary.at(s, pos) in ?0..?9 do
      digit_run(s, pos, 0)
    else
      :error
    end
  end

  defp digit_run(s, pos, value) do
    n = byte_size(s)

    if pos < n and :binary.at(s, pos) in ?0..?9 do
      digit_run(s, pos + 1, value * 10 + (:binary.at(s, pos) - 48))
    else
      {:ok, value, pos}
    end
  end

  defp functional_codepoint_of_num(n) do
    case n do
      2 -> {:ok, @cp_insert}
      3 -> {:ok, @cp_delete}
      5 -> {:ok, @cp_page_up}
      6 -> {:ok, @cp_page_down}
      7 -> {:ok, @cp_home}
      8 -> {:ok, @cp_end}
      11 -> {:ok, @cp_f1}
      12 -> {:ok, @cp_f2}
      13 -> {:ok, @cp_f3}
      14 -> {:ok, @cp_f4}
      15 -> {:ok, @cp_f5}
      17 -> {:ok, @cp_f6}
      18 -> {:ok, @cp_f7}
      19 -> {:ok, @cp_f8}
      20 -> {:ok, @cp_f9}
      21 -> {:ok, @cp_f10}
      23 -> {:ok, @cp_f11}
      24 -> {:ok, @cp_f12}
      _ -> :error
    end
  end

  defp parse_1_semi_form(data) do
    if String.starts_with?(data, "\e[1;") do
      n = byte_size(data)

      case parse_digit_run(data, 4) do
        {:ok, mod_value, pos} ->
          if pos < n and :binary.at(data, pos) == ?: do
            case parse_digit_run(data, pos + 1) do
              {:ok, _, pos} -> finalize_1_semi(data, n, pos, mod_value)
              :error -> nil
            end
          else
            finalize_1_semi(data, n, pos, mod_value)
          end

        :error ->
          nil
      end
    else
      nil
    end
  end

  defp finalize_1_semi(data, n, pos, mod_value) do
    if pos != n - 1 do
      nil
    else
      case :binary.at(data, n - 1) do
        ?A -> %CsiModSequence{codepoint: @cp_up, modifier: mod_value - 1}
        ?B -> %CsiModSequence{codepoint: @cp_down, modifier: mod_value - 1}
        ?C -> %CsiModSequence{codepoint: @cp_right, modifier: mod_value - 1}
        ?D -> %CsiModSequence{codepoint: @cp_left, modifier: mod_value - 1}
        ?H -> %CsiModSequence{codepoint: @cp_home, modifier: mod_value - 1}
        ?F -> %CsiModSequence{codepoint: @cp_end, modifier: mod_value - 1}
        _ -> nil
      end
    end
  end

  defp parse_functional_form(data) do
    n = byte_size(data)

    if n < 6 or not String.starts_with?(data, "\e[") or
         :binary.at(data, n - 1) != ?~ do
      nil
    else
      case parse_digit_run(data, 2) do
        {:ok, key_num, pos} ->
          {semi, pos} = parse_component(data, n, pos, ?;)
          {colon, pos} = parse_component(data, n, pos, ?:)

          if semi == :invalid or colon == :invalid or pos != n - 1 do
            nil
          else
            mod_value =
              case semi do
                {:ok, v} -> v
                _ -> 1
              end

            case functional_codepoint_of_num(key_num) do
              {:ok, cp} ->
                %CsiModSequence{codepoint: cp, modifier: mod_value - 1}

              :error ->
                nil
            end
          end

        :error ->
          nil
      end
    end
  end

  defp parse_component(data, n, pos, sep) do
    if pos < n - 1 and :binary.at(data, pos) == sep do
      case parse_digit_run(data, pos + 1) do
        {:ok, v, pos} -> {{:ok, v}, pos}
        :error -> {:invalid, pos + 1}
      end
    else
      {:absent, pos}
    end
  end

  defp parse_fkey_form(data) do
    n = byte_size(data)

    if n < 3 or not String.starts_with?(data, "\e[") do
      nil
    else
      case :binary.at(data, n - 1) do
        final when final in [?P, ?Q, ?S] ->
          cp =
            case final do
              ?P -> @cp_f1
              ?Q -> @cp_f2
              _ -> @cp_f4
            end

          if n == 3 do
            %CsiModSequence{codepoint: cp, modifier: 0}
          else
            if not String.starts_with?(binary_part(data, 2, n - 3), "1;") do
              nil
            else
              case parse_digit_run(data, 4) do
                {:ok, mod_value, pos} ->
                  if pos < n and :binary.at(data, pos) == ?: do
                    case parse_digit_run(data, pos + 1) do
                      {:ok, _, pos} -> finalize_fkey(n, pos, cp, mod_value)
                      :error -> nil
                    end
                  else
                    finalize_fkey(n, pos, cp, mod_value)
                  end

                :error ->
                  nil
              end
            end
          end

        _ ->
          nil
      end
    end
  end

  defp finalize_fkey(n, pos, cp, mod_value) do
    if pos != n - 1 do
      nil
    else
      %CsiModSequence{codepoint: cp, modifier: mod_value - 1}
    end
  end

  defp parse_csi_modifier_sequence(data) do
    case parse_1_semi_form(data) do
      %CsiModSequence{} = seq ->
        seq

      nil ->
        case parse_functional_form(data) do
          %CsiModSequence{} = seq -> seq
          nil -> parse_fkey_form(data)
        end
    end
  end

  defp parse_modify_other_keys_sequence(data) do
    n = byte_size(data)

    if n < 6 or not String.starts_with?(data, "\e[27;") or
         :binary.at(data, n - 1) != ?~ do
      nil
    else
      body = binary_part(data, 5, n - 6)

      case :binary.split(body, ";", [:global]) do
        [mod_part, code_part] ->
          mod_value = Utils.parse_sgr_int(mod_part)
          codepoint = Utils.parse_sgr_int(code_part)

          if not is_nil(mod_value) and not is_nil(codepoint) do
            %CsiModSequence{codepoint: codepoint, modifier: mod_value - 1}
          else
            nil
          end

        _ ->
          nil
      end
    end
  end

  defp matches_csi_sequence(data, expected_codepoint, expected_modifier) do
    case parse_csi_modifier_sequence(data) do
      nil ->
        false

      %CsiModSequence{codepoint: codepoint, modifier: modifier} ->
        actual_mod = modifier &&& bnot(@lock_mask)
        expected_mod = expected_modifier &&& bnot(@lock_mask)

        normalized_cp =
          normalize_shifted_letter_identity_codepoint(codepoint, modifier)

        normalized_expected =
          normalize_shifted_letter_identity_codepoint(
            expected_codepoint,
            expected_modifier
          )

        actual_mod == expected_mod and normalized_cp == normalized_expected
    end
  end

  defp matches_modify_other_keys(data, expected_keycode, expected_modifier) do
    case parse_modify_other_keys_sequence(data) do
      %CsiModSequence{codepoint: codepoint, modifier: modifier} ->
        codepoint == expected_keycode and modifier == expected_modifier

      nil ->
        false
    end
  end

  defp matches_printable_modify_other_keys(
         data,
         expected_keycode,
         expected_modifier
       ) do
    case parse_modify_other_keys_sequence(data) do
      nil ->
        false

      %CsiModSequence{codepoint: codepoint, modifier: modifier} ->
        physical_match =
          modifier == expected_modifier and
            normalize_shifted_letter_identity_codepoint(codepoint, modifier) ==
              normalize_shifted_letter_identity_codepoint(
                expected_keycode,
                expected_modifier
              )

        if physical_match do
          true
        else
          case get_logical_shifted_symbol_candidate(
                 codepoint,
                 modifier,
                 @shifted_symbol_keys
               ) do
            %ShiftedSymbol{ss_codepoint: codepoint, ss_modifier: modifier} ->
              modifier == expected_modifier and codepoint == expected_keycode

            nil ->
              false
          end
        end
    end
  end

  defp format_key_name_with_modifiers(key_name, modifier) do
    effective_mod = modifier &&& bnot(@lock_mask)

    supported_modifier_mask =
      @mod_shift ||| @mod_ctrl ||| @mod_alt ||| @mod_super

    if (effective_mod &&& bnot(supported_modifier_mask)) != 0 do
      nil
    else
      mods =
        [
          if((effective_mod &&& @mod_shift) != 0, do: "shift+", else: ""),
          if((effective_mod &&& @mod_ctrl) != 0, do: "ctrl+", else: ""),
          if((effective_mod &&& @mod_alt) != 0, do: "alt+", else: ""),
          if((effective_mod &&& @mod_super) != 0, do: "super+", else: "")
        ]
        |> IO.iodata_to_binary()

      mods <> key_name
    end
  end

  def parse_key_id(key_id) do
    strip_modifiers(String.downcase(key_id), false, false, false, false)
  end

  defp strip_modifiers("shift+" <> _rest, _ctrl, true, _alt, _sup), do: nil

  defp strip_modifiers("shift+" <> rest, ctrl, false, alt, sup),
    do: strip_modifiers(rest, ctrl, true, alt, sup)

  defp strip_modifiers("alt+" <> _rest, _ctrl, _shift, true, _sup), do: nil

  defp strip_modifiers("alt+" <> rest, ctrl, shift, false, sup),
    do: strip_modifiers(rest, ctrl, shift, true, sup)

  defp strip_modifiers("ctrl+" <> _rest, true, _shift, _alt, _sup), do: nil

  defp strip_modifiers("ctrl+" <> rest, false, shift, alt, sup),
    do: strip_modifiers(rest, true, shift, alt, sup)

  defp strip_modifiers("super+" <> _rest, _ctrl, _shift, _alt, true), do: nil

  defp strip_modifiers("super+" <> rest, ctrl, shift, alt, false),
    do: strip_modifiers(rest, ctrl, shift, alt, true)

  defp strip_modifiers("", _ctrl, _shift, _alt, _sup), do: nil

  defp strip_modifiers(key, ctrl, shift, alt, sup) do
    if String.contains?(key, "+") and key != "+" do
      nil
    else
      %ParsedKeyId{
        pk_key: key,
        pk_ctrl: ctrl,
        pk_shift: shift,
        pk_alt: alt,
        pk_super: sup
      }
    end
  end

  defp functional_codepoint_of_key(key) do
    case key do
      "f1" -> @cp_f1
      "f2" -> @cp_f2
      "f3" -> @cp_f3
      "f4" -> @cp_f4
      "f5" -> @cp_f5
      "f6" -> @cp_f6
      "f7" -> @cp_f7
      "f8" -> @cp_f8
      "f9" -> @cp_f9
      "f10" -> @cp_f10
      "f11" -> @cp_f11
      "f12" -> @cp_f12
      _ -> 0
    end
  end

  defp matches_single_char(data, key, modifier) do
    c = :binary.at(key, 0)
    codepoint = c
    raw_ctrl = raw_ctrl_char(key)
    is_letter = c in ?a..?z
    is_digit = c in ?0..?9
    is_symbol = String.contains?(@symbol_keys, <<c>>)

    csi_or_printable = fn mod_bits ->
      matches_csi_sequence(data, codepoint, mod_bits) or
        matches_printable_modify_other_keys(data, codepoint, mod_bits)
    end

    ctrl_alt_legacy =
      if modifier == @mod_ctrl + @mod_alt do
        case raw_ctrl do
          {:ok, rc} -> data == "\e" <> rc
          :error -> false
        end
      else
        false
      end

    cond do
      ctrl_alt_legacy ->
        true

      modifier == @mod_alt and (is_letter or is_digit or is_symbol) and
          data == "\e" <> key ->
        true

      modifier == @mod_ctrl ->
        case raw_ctrl do
          {:ok, rc} -> data == rc or csi_or_printable.(@mod_ctrl)
          :error -> csi_or_printable.(@mod_ctrl)
        end

      modifier == @mod_shift + @mod_ctrl ->
        csi_or_printable.(@mod_shift + @mod_ctrl)

      modifier == @mod_shift ->
        if is_letter and data == <<codepoint - 32>> do
          true
        else
          csi_or_printable.(@mod_shift)
        end

      modifier != 0 ->
        csi_or_printable.(modifier)

      true ->
        data == key or csi_or_printable.(0)
    end
  end

  def matches_key(data, key_id) do
    case parse_key_id(key_id) do
      nil ->
        false

      %ParsedKeyId{
        pk_key: key,
        pk_ctrl: ctrl,
        pk_shift: shift,
        pk_alt: alt,
        pk_super: sup
      } ->
        modifier =
          Enum.sum([
            if(shift, do: @mod_shift, else: 0),
            if(alt, do: @mod_alt, else: 0),
            if(ctrl, do: @mod_ctrl, else: 0),
            if(sup, do: @mod_super, else: 0)
          ])

        case key do
          k when k in ["escape", "esc"] ->
            modifier == 0 and
              (data == "\e" or matches_csi_sequence(data, @cp_escape, 0) or
                 matches_modify_other_keys(data, @cp_escape, 0))

          "space" ->
            if modifier == @mod_ctrl and data == <<0>> do
              true
            else
              if modifier == @mod_alt and data == "\e " do
                true
              else
                if modifier == 0 do
                  data == " " or matches_csi_sequence(data, @cp_space, 0) or
                    matches_modify_other_keys(data, @cp_space, 0)
                else
                  matches_csi_sequence(data, @cp_space, modifier) or
                    matches_modify_other_keys(data, @cp_space, modifier)
                end
              end
            end

          "tab" ->
            if modifier == @mod_shift do
              data == "\e[Z" or matches_csi_sequence(data, @cp_tab, @mod_shift) or
                matches_modify_other_keys(data, @cp_tab, @mod_shift)
            else
              if modifier == 0 do
                data == "\t" or matches_csi_sequence(data, @cp_tab, 0)
              else
                matches_csi_sequence(data, @cp_tab, modifier) or
                  matches_modify_other_keys(data, @cp_tab, modifier)
              end
            end

          k when k in ["enter", "return"] ->
            if modifier == @mod_shift do
              matches_csi_sequence(data, @cp_enter, @mod_shift) or
                matches_csi_sequence(data, @cp_kp_enter, @mod_shift) or
                matches_modify_other_keys(data, @cp_enter, @mod_shift)
            else
              if modifier == @mod_alt do
                matches_csi_sequence(data, @cp_enter, @mod_alt) or
                  matches_csi_sequence(data, @cp_kp_enter, @mod_alt) or
                  matches_modify_other_keys(data, @cp_enter, @mod_alt) or
                  data == "\e\r"
              else
                if modifier == 0 do
                  data == "\r" or data == "\n" or
                    data == "\eOM" or matches_csi_sequence(data, @cp_enter, 0) or
                    matches_csi_sequence(data, @cp_kp_enter, 0)
                else
                  matches_csi_sequence(data, @cp_enter, modifier) or
                    matches_csi_sequence(data, @cp_kp_enter, modifier) or
                    matches_modify_other_keys(data, @cp_enter, modifier)
                end
              end
            end

          "backspace" ->
            if modifier == @mod_alt do
              data == "\e\x7f" or data == "\e\b" or
                matches_csi_sequence(data, @cp_backspace, @mod_alt) or
                matches_modify_other_keys(data, @cp_backspace, @mod_alt)
            else
              if modifier == @mod_ctrl do
                matches_raw_backspace(data, @mod_ctrl) or
                  matches_csi_sequence(data, @cp_backspace, @mod_ctrl) or
                  matches_modify_other_keys(data, @cp_backspace, @mod_ctrl)
              else
                if modifier == 0 do
                  matches_raw_backspace(data, 0) or
                    matches_csi_sequence(data, @cp_backspace, 0) or
                    matches_modify_other_keys(data, @cp_backspace, 0)
                else
                  matches_csi_sequence(data, @cp_backspace, modifier) or
                    matches_modify_other_keys(data, @cp_backspace, modifier)
                end
              end
            end

          "insert" ->
            if modifier == 0 do
              matches_legacy_sequence(data, legacy_key_sequences("insert")) or
                matches_csi_sequence(data, @cp_insert, 0)
            else
              matches_legacy_modifier_sequence(data, "insert", modifier) or
                matches_csi_sequence(data, @cp_insert, modifier)
            end

          "delete" ->
            if modifier == 0 do
              matches_legacy_sequence(data, legacy_key_sequences("delete")) or
                matches_csi_sequence(data, @cp_delete, 0)
            else
              matches_legacy_modifier_sequence(data, "delete", modifier) or
                matches_csi_sequence(data, @cp_delete, modifier)
            end

          "clear" ->
            if modifier == 0 do
              matches_legacy_sequence(data, legacy_key_sequences("clear"))
            else
              matches_legacy_modifier_sequence(data, "clear", modifier)
            end

          "home" ->
            if modifier == 0 do
              matches_legacy_sequence(data, legacy_key_sequences("home")) or
                matches_csi_sequence(data, @cp_home, 0)
            else
              matches_legacy_modifier_sequence(data, "home", modifier) or
                matches_csi_sequence(data, @cp_home, modifier)
            end

          "end" ->
            if modifier == 0 do
              matches_legacy_sequence(data, legacy_key_sequences("end")) or
                matches_csi_sequence(data, @cp_end, 0)
            else
              matches_legacy_modifier_sequence(data, "end", modifier) or
                matches_csi_sequence(data, @cp_end, modifier)
            end

          "pageup" ->
            if modifier == 0 do
              matches_legacy_sequence(data, legacy_key_sequences("pageUp")) or
                matches_csi_sequence(data, @cp_page_up, 0)
            else
              matches_legacy_modifier_sequence(data, "pageUp", modifier) or
                matches_csi_sequence(data, @cp_page_up, modifier)
            end

          "pagedown" ->
            if modifier == 0 do
              matches_legacy_sequence(data, legacy_key_sequences("pageDown")) or
                matches_csi_sequence(data, @cp_page_down, 0)
            else
              matches_legacy_modifier_sequence(data, "pageDown", modifier) or
                matches_csi_sequence(data, @cp_page_down, modifier)
            end

          "up" ->
            if modifier == @mod_alt do
              data == "\ep" or matches_csi_sequence(data, @cp_up, @mod_alt)
            else
              if modifier == 0 do
                matches_legacy_sequence(data, legacy_key_sequences("up")) or
                  matches_csi_sequence(data, @cp_up, 0)
              else
                matches_legacy_modifier_sequence(data, "up", modifier) or
                  matches_csi_sequence(data, @cp_up, modifier)
              end
            end

          "down" ->
            if modifier == @mod_alt do
              data == "\en" or matches_csi_sequence(data, @cp_down, @mod_alt)
            else
              if modifier == 0 do
                matches_legacy_sequence(data, legacy_key_sequences("down")) or
                  matches_csi_sequence(data, @cp_down, 0)
              else
                matches_legacy_modifier_sequence(data, "down", modifier) or
                  matches_csi_sequence(data, @cp_down, modifier)
              end
            end

          "left" ->
            if modifier == @mod_alt do
              data == "\e[1;3D" or data == "\eB" or
                data == "\eb" or matches_csi_sequence(data, @cp_left, @mod_alt)
            else
              if modifier == @mod_ctrl do
                data == "\e[1;5D" or
                  matches_legacy_modifier_sequence(data, "left", @mod_ctrl) or
                  matches_csi_sequence(data, @cp_left, @mod_ctrl)
              else
                if modifier == 0 do
                  matches_legacy_sequence(data, legacy_key_sequences("left")) or
                    matches_csi_sequence(data, @cp_left, 0)
                else
                  matches_legacy_modifier_sequence(data, "left", modifier) or
                    matches_csi_sequence(data, @cp_left, modifier)
                end
              end
            end

          "right" ->
            if modifier == @mod_alt do
              data == "\e[1;3C" or data == "\eF" or
                data == "\ef" or matches_csi_sequence(data, @cp_right, @mod_alt)
            else
              if modifier == @mod_ctrl do
                data == "\e[1;5C" or
                  matches_legacy_modifier_sequence(data, "right", @mod_ctrl) or
                  matches_csi_sequence(data, @cp_right, @mod_ctrl)
              else
                if modifier == 0 do
                  matches_legacy_sequence(data, legacy_key_sequences("right")) or
                    matches_csi_sequence(data, @cp_right, 0)
                else
                  matches_legacy_modifier_sequence(data, "right", modifier) or
                    matches_csi_sequence(data, @cp_right, modifier)
                end
              end
            end

          k
          when k in [
                 "f1",
                 "f2",
                 "f3",
                 "f4",
                 "f5",
                 "f6",
                 "f7",
                 "f8",
                 "f9",
                 "f10",
                 "f11",
                 "f12"
               ] ->
            if modifier == 0 and
                 matches_legacy_sequence(data, legacy_key_sequences(k)) do
              true
            else
              matches_csi_sequence(
                data,
                functional_codepoint_of_key(k),
                modifier
              )
            end

          key ->
            byte_size(key) == 1 and
              (
                c = :binary.at(key, 0)

                c in ?a..?z or c in ?0..?9 or
                  String.contains?(@symbol_keys, <<c>>)
              ) and matches_single_char(data, key, modifier)
        end
    end
  end

  defp format_parsed_key(codepoint, modifier) do
    identity_cp =
      normalize_shifted_letter_identity_codepoint(codepoint, modifier)

    is_known_symbol =
      identity_cp >= 0 and identity_cp <= 255 and
        String.contains?(@symbol_keys, <<identity_cp>>)

    case parsed_key_name(identity_cp, is_known_symbol) do
      nil -> nil
      name -> format_key_name_with_modifiers(name, modifier)
    end
  end

  defp parsed_key_name(identity_cp, is_known_symbol) do
    cond do
      identity_cp == @cp_escape ->
        "escape"

      identity_cp == @cp_tab ->
        "tab"

      identity_cp == @cp_enter or identity_cp == @cp_kp_enter ->
        "enter"

      identity_cp == @cp_space ->
        "space"

      identity_cp == @cp_backspace ->
        "backspace"

      identity_cp == @cp_delete ->
        "delete"

      identity_cp == @cp_insert ->
        "insert"

      identity_cp == @cp_home ->
        "home"

      identity_cp == @cp_end ->
        "end"

      identity_cp == @cp_page_up ->
        "pageUp"

      identity_cp == @cp_page_down ->
        "pageDown"

      identity_cp <= @cp_f1 and identity_cp >= @cp_f12 ->
        "f" <> Integer.to_string(@cp_f1 - identity_cp + 1)

      identity_cp == @cp_up ->
        "up"

      identity_cp == @cp_down ->
        "down"

      identity_cp == @cp_left ->
        "left"

      identity_cp == @cp_right ->
        "right"

      identity_cp in ?0..?9 ->
        <<identity_cp>>

      identity_cp in ?a..?z ->
        <<identity_cp>>

      is_known_symbol ->
        <<identity_cp>>

      true ->
        nil
    end
  end

  defp encode_utf_8(codepoint) do
    if codepoint < 0 or codepoint > 0x10FFFF or
         (codepoint >= 0xD800 and codepoint <= 0xDFFF) do
      nil
    else
      <<codepoint::utf8>>
    end
  end

  def parse_key(data) do
    case parse_csi_modifier_sequence(data) do
      %CsiModSequence{codepoint: codepoint, modifier: modifier} ->
        format_parsed_key(codepoint, modifier)

      nil ->
        case parse_modify_other_keys_sequence(data) do
          %CsiModSequence{codepoint: codepoint, modifier: modifier} ->
            case get_logical_shifted_symbol_candidate(
                   codepoint,
                   modifier,
                   @shifted_symbol_keys
                 ) do
              %ShiftedSymbol{ss_codepoint: codepoint, ss_modifier: modifier} ->
                format_parsed_key(codepoint, modifier)

              nil ->
                format_parsed_key(codepoint, modifier)
            end

          nil ->
            parse_key_fallback(data)
        end
    end
  end

  defp parse_key_fallback(data) do
    case lookup_legacy_sequence_key_id(data) do
      key_id when is_binary(key_id) ->
        key_id

      nil ->
        cond do
          data == "\e" ->
            "escape"

          data == "\x1c" ->
            "ctrl+\\"

          data == "\x1d" ->
            "ctrl+]"

          data == "\x1f" ->
            "ctrl+-"

          data == "\e\e" ->
            "ctrl+alt+["

          data == "\e\x1c" ->
            "ctrl+alt+\\"

          data == "\e\x1d" ->
            "ctrl+alt+]"

          data == "\e\x1f" ->
            "ctrl+alt+-"

          data == "\t" ->
            "tab"

          data == "\r" or data == "\n" or data == "\eOM" ->
            "enter"

          data == <<0>> ->
            "ctrl+space"

          data == " " ->
            "space"

          data == "\x7f" ->
            "backspace"

          data == "\x08" ->
            if is_windows_terminal_session(),
              do: "ctrl+backspace",
              else: "backspace"

          data == "\e[Z" ->
            "shift+tab"

          data == "\e\r" ->
            "alt+enter"

          data == "\e " ->
            "alt+space"

          data == "\e\x7f" or data == "\e\b" ->
            "alt+backspace"

          data == "\eB" ->
            "alt+left"

          data == "\eF" ->
            "alt+right"

          byte_size(data) == 2 and :binary.at(data, 0) == 0x1B ->
            code = :binary.at(data, 1)

            cond do
              code >= 1 and code <= 26 ->
                "ctrl+alt+" <> <<code + 96>>

              (code >= 97 and code <= 122) or (code >= 48 and code <= 57) or
                  String.contains?(@symbol_keys, <<code>>) ->
                "alt+" <> <<code>>

              true ->
                nil
            end

          data == "\e[A" ->
            "up"

          data == "\e[B" ->
            "down"

          data == "\e[C" ->
            "right"

          data == "\e[D" ->
            "left"

          data == "\e[H" or data == "\eOH" ->
            "home"

          data == "\e[F" or data == "\eOF" ->
            "end"

          data == "\e[3~" ->
            "delete"

          data == "\e[5~" ->
            "pageUp"

          data == "\e[6~" ->
            "pageDown"

          byte_size(data) == 1 ->
            code = :binary.at(data, 0)

            cond do
              code >= 1 and code <= 26 -> "ctrl+" <> <<code + 96>>
              code >= 32 and code <= 126 -> data
              true -> nil
            end

          true ->
            nil
        end
    end
  end

  def decode_printable_key(data) do
    case parse_modify_other_keys_sequence(data) do
      nil ->
        nil

      %CsiModSequence{codepoint: codepoint, modifier: modifier} ->
        modifier = modifier &&& bnot(@lock_mask)

        if (modifier &&& bnot(@mod_shift)) != 0 do
          nil
        else
          if codepoint < 32 do
            nil
          else
            encode_utf_8(codepoint)
          end
        end
    end
  end
end
