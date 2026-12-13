-module(pi_ansi_tracker).

-export([
    tracker_create/0,
    tracker_reset/1,
    tracker_process/2,
    tracker_active_codes/1,
    tracker_active_background_code/1,
    tracker_has_active_codes/1,
    tracker_line_end_reset/1,
    update_tracker_from_text/2
]).

-export_type([tracker/0]).

-type tracker() :: #{
    bold := boolean(),
    dim := boolean(),
    italic := boolean(),
    underline := boolean(),
    blink := boolean(),
    inverse := boolean(),
    hidden := boolean(),
    strikethrough := boolean(),
    fg_color := binary() | nil,
    bg_color := binary() | nil
}.

-spec tracker_create() -> tracker().
-spec tracker_reset(tracker()) -> tracker().
-spec tracker_process(tracker(), binary()) -> tracker().
-spec tracker_active_codes(tracker()) -> binary().
-spec tracker_active_background_code(tracker()) -> binary().
-spec tracker_has_active_codes(tracker()) -> boolean().
-spec tracker_line_end_reset(tracker()) -> binary().
-spec update_tracker_from_text(binary(), tracker()) -> tracker().

tracker_create() ->
    #{
        bold => false,
        dim => false,
        italic => false,
        underline => false,
        blink => false,
        inverse => false,
        hidden => false,
        strikethrough => false,
        fg_color => nil,
        bg_color => nil
    }.

tracker_reset(_T) -> tracker_create().

tracker_process(T, AnsiCode) ->
    N = byte_size(AnsiCode),
    case
        N >= 3 andalso binary:at(AnsiCode, 0) =:= 16#1B andalso
            binary:at(AnsiCode, 1) =:= 16#5B andalso
            binary:at(AnsiCode, N - 1) =:= 16#6D
    of
        false ->
            T;
        true ->
            Params = binary_part(AnsiCode, 2, N - 3),
            case Params of
                <<>> ->
                    tracker_reset(T);
                <<"0">> ->
                    tracker_reset(T);
                _ ->
                    Arr = binary:split(Params, <<";">>, [global]),
                    do_process(T, Arr, 0)
            end
    end.

do_process(T, Arr, I) when I >= length(Arr) ->
    T;
do_process(T, Arr, I) ->
    Param = lists:nth(I + 1, Arr),
    {T1, Advance} = apply_param(T, Arr, I, Param),
    do_process(T1, Arr, I + Advance).

apply_param(T, Arr, I, Param) ->
    case pi_utils:parse_sgr_int(Param) of
        nil ->
            {T, 1};
        38 ->
            color_param(T, Arr, I, 38);
        48 ->
            color_param(T, Arr, I, 48);
        Code ->
            {apply_code(T, Code), 1}
    end.

color_param(T, Arr, I, Code) ->
    Alen = length(Arr),
    Next = nth_or_nil(Arr, I + 1),
    case true of
        _ when I + 2 < Alen andalso Next =:= <<"5">> ->
            S = join_slice(Arr, I, 3),
            T1 =
                case Code of
                    38 -> T#{fg_color := S};
                    48 -> T#{bg_color := S}
                end,
            {T1, 3};
        _ when I + 4 < Alen andalso Next =:= <<"2">> ->
            S = join_slice(Arr, I, 5),
            T1 =
                case Code of
                    38 -> T#{fg_color := S};
                    48 -> T#{bg_color := S}
                end,
            {T1, 5};
        _ ->
            {T, 1}
    end.

apply_code(T, 0) ->
    tracker_reset(T);
apply_code(T, 1) ->
    T#{bold := true};
apply_code(T, 2) ->
    T#{dim := true};
apply_code(T, 3) ->
    T#{italic := true};
apply_code(T, 4) ->
    T#{underline := true};
apply_code(T, 5) ->
    T#{blink := true};
apply_code(T, 7) ->
    T#{inverse := true};
apply_code(T, 8) ->
    T#{hidden := true};
apply_code(T, 9) ->
    T#{strikethrough := true};
apply_code(T, 21) ->
    T#{bold := false};
apply_code(T, 22) ->
    T#{bold := false, dim := false};
apply_code(T, 23) ->
    T#{italic := false};
apply_code(T, 24) ->
    T#{underline := false};
apply_code(T, 25) ->
    T#{blink := false};
apply_code(T, 27) ->
    T#{inverse := false};
apply_code(T, 28) ->
    T#{hidden := false};
apply_code(T, 29) ->
    T#{strikethrough := false};
apply_code(T, 39) ->
    T#{fg_color := nil};
apply_code(T, 49) ->
    T#{bg_color := nil};
apply_code(T, C) when
    (C >= 30 andalso C =< 37) orelse (C >= 90 andalso C =< 97)
->
    T#{fg_color := integer_to_binary(C)};
apply_code(T, C) when
    (C >= 40 andalso C =< 47) orelse (C >= 100 andalso C =< 107)
->
    T#{bg_color := integer_to_binary(C)};
apply_code(T, _C) ->
    T.

tracker_active_codes(T) ->
    Codes =
        lists:append([
            case maps:get(bold, T) of
                true -> [<<"1">>];
                false -> []
            end,
            case maps:get(dim, T) of
                true -> [<<"2">>];
                false -> []
            end,
            case maps:get(italic, T) of
                true -> [<<"3">>];
                false -> []
            end,
            case maps:get(underline, T) of
                true -> [<<"4">>];
                false -> []
            end,
            case maps:get(blink, T) of
                true -> [<<"5">>];
                false -> []
            end,
            case maps:get(inverse, T) of
                true -> [<<"7">>];
                false -> []
            end,
            case maps:get(hidden, T) of
                true -> [<<"8">>];
                false -> []
            end,
            case maps:get(strikethrough, T) of
                true -> [<<"9">>];
                false -> []
            end,
            case maps:get(fg_color, T) of
                nil -> [];
                Fg -> [Fg]
            end,
            case maps:get(bg_color, T) of
                nil -> [];
                Bg -> [Bg]
            end
        ]),
    case Codes of
        [] -> <<>>;
        _ -> <<"\e[", (join(Codes, <<";">>))/binary, "m">>
    end.

tracker_active_background_code(T) ->
    case maps:get(bg_color, T) of
        nil -> <<>>;
        C -> <<"\e[", C/binary, "m">>
    end.

tracker_has_active_codes(T) ->
    maps:get(bold, T) orelse maps:get(dim, T) orelse maps:get(italic, T) orelse
        maps:get(underline, T) orelse maps:get(blink, T) orelse
        maps:get(inverse, T) orelse
        maps:get(hidden, T) orelse maps:get(strikethrough, T) orelse
        maps:get(fg_color, T) =/= nil orelse maps:get(bg_color, T) =/= nil.

tracker_line_end_reset(T) ->
    Reset0 = <<>>,
    Reset1 =
        case maps:get(underline, T) of
            true -> <<Reset0/binary, "\e[24m">>;
            false -> Reset0
        end,
    case maps:get(strikethrough, T) of
        true -> <<Reset1/binary, "\e[29m">>;
        false -> Reset1
    end.

update_tracker_from_text(Text, Tracker) ->
    update_tracker(Text, 0, Tracker).

update_tracker(Text, I, Tracker) ->
    N = byte_size(Text),
    case I >= N of
        true ->
            Tracker;
        false ->
            case pi_ansi:ansi_code_length(Text, I) of
                Len when Len > 0 ->
                    update_tracker(
                        Text,
                        I + Len,
                        tracker_process(Tracker, binary_part(Text, I, Len))
                    );
                _ ->
                    update_tracker(Text, I + 1, Tracker)
            end
    end.

nth_or_nil(List, N) ->
    try
        lists:nth(N + 1, List)
    catch
        _:_ -> nil
    end.

join([], _Sep) ->
    <<>>;
join([H | T], Sep) ->
    lists:foldl(fun(X, Acc) -> <<Acc/binary, Sep/binary, X/binary>> end, H, T).

join_slice(List, Start, Len) ->
    Sub = lists:sublist(lists:nthtail(Start, List), Len),
    join(Sub, <<";">>).
