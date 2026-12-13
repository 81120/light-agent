-module(pi_ansi).

-export([
    ansi_code_length/2,
    extract_ansi_code/2,
    extract_ansi_codes/1,
    strip_terminal_sequences/1,
    is_printable_ascii/1,
    replace_control_characters/1,
    plain_chunk/3
]).

-spec ansi_code_length(binary(), non_neg_integer()) -> non_neg_integer().
-spec extract_ansi_code(binary(), non_neg_integer()) ->
    {binary(), pos_integer()} | nil.
-spec extract_ansi_codes(binary()) -> binary().
-spec strip_terminal_sequences(binary()) -> binary().
-spec is_printable_ascii(binary()) -> boolean().
-spec replace_control_characters(binary()) -> binary().
-spec plain_chunk(binary(), non_neg_integer(), non_neg_integer()) ->
    {non_neg_integer(), binary()}.

ansi_code_length(S, Pos) ->
    N = byte_size(S),
    case Pos >= N orelse binary:at(S, Pos) =/= 16#1B of
        true ->
            0;
        false ->
            case Pos + 1 >= N of
                true ->
                    0;
                false ->
                    case binary:at(S, Pos + 1) of
                        $[ ->
                            csi_length(S, Pos + 2, Pos, N);
                        Ch when Ch =:= $]; Ch =:= $_ ->
                            osc_length(S, Pos + 2, Pos, N);
                        _ ->
                            0
                    end
            end
    end.

csi_length(_S, J, _Pos, N) when J >= N ->
    0;
csi_length(S, J, Pos, N) ->
    case binary:at(S, J) of
        Ch when Ch =:= $m; Ch =:= $G; Ch =:= $K; Ch =:= $H; Ch =:= $J ->
            J + 1 - Pos;
        _ ->
            csi_length(S, J + 1, Pos, N)
    end.

osc_length(_S, J, _Pos, N) when J >= N ->
    0;
osc_length(S, J, Pos, N) ->
    C = binary:at(S, J),
    IsEscBackslash = J + 1 < N andalso binary:at(S, J + 1) =:= 16#5C,
    case true of
        _ when C =:= 16#07 ->
            J + 1 - Pos;
        _ when C =:= 16#1B andalso IsEscBackslash ->
            J + 2 - Pos;
        _ ->
            osc_length(S, J + 1, Pos, N)
    end.

extract_ansi_code(S, Pos) ->
    case ansi_code_length(S, Pos) of
        Len when Len > 0 -> {binary_part(S, Pos, Len), Len};
        _ -> nil
    end.

extract_ansi_codes(S) ->
    iolist_to_binary(lists:reverse(extract_ansi_codes(S, 0, []))).

extract_ansi_codes(S, I, Acc) ->
    N = byte_size(S),
    case I >= N of
        true ->
            Acc;
        false ->
            case ansi_code_length(S, I) of
                Len when Len > 0 ->
                    extract_ansi_codes(S, I + Len, [
                        binary_part(S, I, Len) | Acc
                    ]);
                _ ->
                    extract_ansi_codes(S, I + 1, Acc)
            end
    end.

strip_terminal_sequences(S) ->
    case binary:match(S, <<16#1B>>) of
        nomatch ->
            S;
        _ ->
            iolist_to_binary(lists:reverse(strip_sequences(S, 0, [])))
    end.

strip_sequences(S, I, Acc) ->
    N = byte_size(S),
    case I >= N of
        true ->
            Acc;
        false ->
            case ansi_code_length(S, I) of
                Len when Len > 0 -> strip_sequences(S, I + Len, Acc);
                _ -> strip_sequences(S, I + 1, [binary:at(S, I) | Acc])
            end
    end.

is_printable_ascii(S) -> printable_ascii_loop(S).

printable_ascii_loop(<<>>) ->
    true;
printable_ascii_loop(<<C, Rest/binary>>) when C >= 16#20, C =< 16#7E ->
    printable_ascii_loop(Rest);
printable_ascii_loop(_) ->
    false.

replace_control_characters(S) ->
    iolist_to_binary(lists:reverse(replace_control_characters(S, false, []))).

replace_control_characters(<<>>, _LastSpace, Acc) ->
    Acc;
replace_control_characters(<<Cp/utf8, Rest/binary>>, LastSpace, Acc) ->
    case is_control(Cp) of
        true ->
            case LastSpace of
                true -> replace_control_characters(Rest, true, Acc);
                false -> replace_control_characters(Rest, true, [$\s | Acc])
            end;
        false ->
            replace_control_characters(Rest, false, [<<Cp/utf8>> | Acc])
    end;
replace_control_characters(<<B, Rest/binary>>, _LastSpace, Acc) ->
    replace_control_characters(Rest, false, [<<B>> | Acc]).

is_control(Cp) -> Cp =< 16#1F orelse (Cp >= 16#7F andalso Cp =< 16#9F).

plain_chunk(Text, I, N) -> plain_chunk(Text, I, N, I).

plain_chunk(Text, End, N, Start) ->
    case End < N andalso ansi_code_length(Text, End) =:= 0 of
        true -> plain_chunk(Text, End + 1, N, Start);
        false -> {End, binary_part(Text, Start, End - Start)}
    end.
