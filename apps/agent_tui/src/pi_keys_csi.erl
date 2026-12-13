-module(pi_keys_csi).

-export([parse_csi_modifier_sequence/1, parse_modify_other_keys_sequence/1]).

-spec parse_csi_modifier_sequence(binary()) -> map() | nil.
-spec parse_modify_other_keys_sequence(binary()) -> map() | nil.

-define(CP_ESCAPE, 27).
-define(CP_TAB, 9).
-define(CP_ENTER, 13).
-define(CP_SPACE, 32).
-define(CP_BACKSPACE, 127).
-define(CP_KP_ENTER, 57414).
-define(CP_UP, -1).
-define(CP_DOWN, -2).
-define(CP_RIGHT, -3).
-define(CP_LEFT, -4).
-define(CP_DELETE, -10).
-define(CP_INSERT, -11).
-define(CP_PAGE_UP, -12).
-define(CP_PAGE_DOWN, -13).
-define(CP_HOME, -14).
-define(CP_END, -15).
-define(CP_F1, -21).
-define(CP_F2, -22).
-define(CP_F3, -23).
-define(CP_F4, -24).
-define(CP_F5, -25).
-define(CP_F6, -26).
-define(CP_F7, -27).
-define(CP_F8, -28).
-define(CP_F9, -29).
-define(CP_F10, -30).
-define(CP_F11, -31).
-define(CP_F12, -32).

parse_digit_run(S, Pos) ->
    N = byte_size(S),
    case
        Pos < N andalso binary:at(S, Pos) >= $0 andalso binary:at(S, Pos) =< $9
    of
        true -> digit_run(S, Pos, 0);
        false -> error
    end.

digit_run(S, Pos, Value) ->
    N = byte_size(S),
    case
        Pos < N andalso binary:at(S, Pos) >= $0 andalso binary:at(S, Pos) =< $9
    of
        true -> digit_run(S, Pos + 1, Value * 10 + (binary:at(S, Pos) - 48));
        false -> {ok, Value, Pos}
    end.

functional_codepoint_of_num(2) -> {ok, ?CP_INSERT};
functional_codepoint_of_num(3) -> {ok, ?CP_DELETE};
functional_codepoint_of_num(5) -> {ok, ?CP_PAGE_UP};
functional_codepoint_of_num(6) -> {ok, ?CP_PAGE_DOWN};
functional_codepoint_of_num(7) -> {ok, ?CP_HOME};
functional_codepoint_of_num(8) -> {ok, ?CP_END};
functional_codepoint_of_num(11) -> {ok, ?CP_F1};
functional_codepoint_of_num(12) -> {ok, ?CP_F2};
functional_codepoint_of_num(13) -> {ok, ?CP_F3};
functional_codepoint_of_num(14) -> {ok, ?CP_F4};
functional_codepoint_of_num(15) -> {ok, ?CP_F5};
functional_codepoint_of_num(17) -> {ok, ?CP_F6};
functional_codepoint_of_num(18) -> {ok, ?CP_F7};
functional_codepoint_of_num(19) -> {ok, ?CP_F8};
functional_codepoint_of_num(20) -> {ok, ?CP_F9};
functional_codepoint_of_num(21) -> {ok, ?CP_F10};
functional_codepoint_of_num(23) -> {ok, ?CP_F11};
functional_codepoint_of_num(24) -> {ok, ?CP_F12};
functional_codepoint_of_num(_) -> error.

parse_1_semi_form(Data) ->
    case starts_with(Data, <<"\e[1;">>) of
        false ->
            nil;
        true ->
            N = byte_size(Data),
            case parse_digit_run(Data, 4) of
                {ok, ModValue, Pos} ->
                    case Pos < N andalso binary:at(Data, Pos) =:= $: of
                        true ->
                            case parse_digit_run(Data, Pos + 1) of
                                {ok, _, Pos2} ->
                                    finalize_1_semi(Data, N, Pos2, ModValue);
                                error ->
                                    nil
                            end;
                        false ->
                            finalize_1_semi(Data, N, Pos, ModValue)
                    end;
                error ->
                    nil
            end
    end.

finalize_1_semi(Data, N, Pos, ModValue) ->
    case Pos =/= N - 1 of
        true ->
            nil;
        false ->
            case binary:at(Data, N - 1) of
                $A -> #{codepoint => ?CP_UP, modifier => ModValue - 1};
                $B -> #{codepoint => ?CP_DOWN, modifier => ModValue - 1};
                $C -> #{codepoint => ?CP_RIGHT, modifier => ModValue - 1};
                $D -> #{codepoint => ?CP_LEFT, modifier => ModValue - 1};
                $H -> #{codepoint => ?CP_HOME, modifier => ModValue - 1};
                $F -> #{codepoint => ?CP_END, modifier => ModValue - 1};
                _ -> nil
            end
    end.

parse_functional_form(Data) ->
    N = byte_size(Data),
    case
        N < 6 orelse not starts_with(Data, <<"\e[">>) orelse
            binary:at(Data, N - 1) =/= $~
    of
        true ->
            nil;
        false ->
            case parse_digit_run(Data, 2) of
                {ok, KeyNum, Pos} ->
                    {Semi, Pos1} = parse_component(Data, N, Pos, $;),
                    {Colon, Pos2} = parse_component(Data, N, Pos1, $:),
                    case
                        Semi =:= invalid orelse Colon =:= invalid orelse
                            Pos2 =/= N - 1
                    of
                        true ->
                            nil;
                        false ->
                            ModValue =
                                case Semi of
                                    {ok, V} -> V;
                                    _ -> 1
                                end,
                            case functional_codepoint_of_num(KeyNum) of
                                {ok, Cp} ->
                                    #{
                                        codepoint => Cp,
                                        modifier => ModValue - 1
                                    };
                                error ->
                                    nil
                            end
                    end;
                error ->
                    nil
            end
    end.

parse_component(Data, N, Pos, Sep) ->
    case Pos < N - 1 andalso binary:at(Data, Pos) =:= Sep of
        false ->
            {absent, Pos};
        true ->
            case parse_digit_run(Data, Pos + 1) of
                {ok, V, Pos2} -> {{ok, V}, Pos2};
                error -> {invalid, Pos + 1}
            end
    end.

parse_fkey_form(Data) ->
    N = byte_size(Data),
    case N < 3 orelse not starts_with(Data, <<"\e[">>) of
        true ->
            nil;
        false ->
            Final = binary:at(Data, N - 1),
            case Final =:= $P orelse Final =:= $Q orelse Final =:= $S of
                false ->
                    nil;
                true ->
                    Cp =
                        case Final of
                            $P -> ?CP_F1;
                            $Q -> ?CP_F2;
                            _ -> ?CP_F4
                        end,
                    case N =:= 3 of
                        true ->
                            #{codepoint => Cp, modifier => 0};
                        false ->
                            Mid = binary_part(Data, 2, N - 3),
                            case starts_with(Mid, <<"1;">>) of
                                false ->
                                    nil;
                                true ->
                                    case parse_digit_run(Data, 4) of
                                        {ok, ModValue, Pos} ->
                                            case
                                                Pos < N andalso
                                                    binary:at(Data, Pos) =:= $:
                                            of
                                                true ->
                                                    case
                                                        parse_digit_run(
                                                            Data, Pos + 1
                                                        )
                                                    of
                                                        {ok, _, Pos2} ->
                                                            finalize_fkey(
                                                                N,
                                                                Pos2,
                                                                Cp,
                                                                ModValue
                                                            );
                                                        error ->
                                                            nil
                                                    end;
                                                false ->
                                                    finalize_fkey(
                                                        N, Pos, Cp, ModValue
                                                    )
                                            end;
                                        error ->
                                            nil
                                    end
                            end
                    end
            end
    end.

finalize_fkey(N, Pos, Cp, ModValue) ->
    case Pos =/= N - 1 of
        true -> nil;
        false -> #{codepoint => Cp, modifier => ModValue - 1}
    end.

parse_csi_modifier_sequence(Data) ->
    case parse_1_semi_form(Data) of
        Seq when is_map(Seq) ->
            Seq;
        nil ->
            case parse_functional_form(Data) of
                Seq when is_map(Seq) -> Seq;
                nil -> parse_fkey_form(Data)
            end
    end.

parse_modify_other_keys_sequence(Data) ->
    N = byte_size(Data),
    case
        N < 6 orelse not starts_with(Data, <<"\e[27;">>) orelse
            binary:at(Data, N - 1) =/= $~
    of
        true ->
            nil;
        false ->
            Body = binary_part(Data, 5, N - 6),
            case binary:split(Body, <<";">>, [global]) of
                [ModPart, CodePart] ->
                    ModValue = parse_sgr_int(ModPart),
                    Codepoint = parse_sgr_int(CodePart),
                    case ModValue =/= nil andalso Codepoint =/= nil of
                        true ->
                            #{codepoint => Codepoint, modifier => ModValue - 1};
                        false ->
                            nil
                    end;
                _ ->
                    nil
            end
    end.

starts_with(Bin, Prefix) ->
    byte_size(Bin) >= byte_size(Prefix) andalso
        binary_part(Bin, 0, byte_size(Prefix)) =:= Prefix.

parse_sgr_int(Bin) ->
    try
        binary_to_integer(Bin)
    catch
        _:_ -> nil
    end.
