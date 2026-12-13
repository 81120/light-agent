-module(pi_truncate).

-export([
    truncate_fragment_to_width/2,
    truncate_to_width/2,
    truncate_to_width/3
]).

-spec truncate_fragment_to_width(binary(), integer()) ->
    {binary(), non_neg_integer()}.
-spec truncate_to_width(binary(), integer()) -> binary().
-spec truncate_to_width(binary(), integer(), [{atom(), term()}]) -> binary().

truncate_fragment_to_width(Text, MaxWidth) ->
    case true of
        _ when MaxWidth =< 0 orelse Text =:= <<>> ->
            {<<>>, 0};
        _ ->
            case pi_ansi:is_printable_ascii(Text) of
                true ->
                    Clipped = binary_part(
                        Text, 0, min(byte_size(Text), MaxWidth)
                    ),
                    {Clipped, byte_size(Clipped)};
                false ->
                    HasAnsi = binary:match(Text, <<16#1B>>) =/= nomatch,
                    HasTabs = binary:match(Text, <<"\t">>) =/= nomatch,
                    case not HasAnsi andalso not HasTabs of
                        true ->
                            {Buf, W, _Stop} =
                                lists:foldl(
                                    fun(G, {B, W0, Stop}) ->
                                        case Stop of
                                            true ->
                                                {B, W0, Stop};
                                            false ->
                                                Gw = pi_utils:cluster_width(G),
                                                case W0 + Gw > MaxWidth of
                                                    true ->
                                                        {B, W0, true};
                                                    false ->
                                                        {
                                                            [G | B],
                                                            W0 + Gw,
                                                            false
                                                        }
                                                end
                                        end
                                    end,
                                    {[], 0, false},
                                    pi_utils:graphemes(Text)
                                ),
                            {iolist_to_binary(lists:reverse(Buf)), W};
                        false ->
                            truncate_fragment_complex(
                                Text, MaxWidth, [], [], 0, 0
                            )
                    end
            end
    end.

truncate_fragment_complex(Text, MaxWidth, Result, Pending, W, I) ->
    N = byte_size(Text),
    case I >= N of
        true ->
            {iolist_to_binary(lists:reverse(Result)), W};
        false ->
            case pi_ansi:ansi_code_length(Text, I) of
                Len when Len > 0 ->
                    truncate_fragment_complex(
                        Text,
                        MaxWidth,
                        Result,
                        [binary_part(Text, I, Len) | Pending],
                        W,
                        I + Len
                    );
                _ ->
                    case binary:at(Text, I) =:= 16#09 of
                        true ->
                            case W + 3 > MaxWidth of
                                true ->
                                    {
                                        iolist_to_binary(lists:reverse(Result)),
                                        W
                                    };
                                false ->
                                    PendingBin = iolist_to_binary(
                                        lists:reverse(Pending)
                                    ),
                                    truncate_fragment_complex(
                                        Text,
                                        MaxWidth,
                                        [$\t, PendingBin | Result],
                                        [],
                                        W + 3,
                                        I + 1
                                    )
                            end;
                        false ->
                            {End, Portion} = tab_terminated_chunk(Text, I, N),
                            {Result1, Pending1, W1, Stop} =
                                lists:foldl(
                                    fun(G, {Res, Pend, W0, Stop0}) ->
                                        case Stop0 of
                                            true ->
                                                {Res, Pend, W0, Stop0};
                                            false ->
                                                Gw = pi_utils:cluster_width(G),
                                                case W0 + Gw > MaxWidth of
                                                    true ->
                                                        {Res, Pend, W0, true};
                                                    false ->
                                                        Pb = iolist_to_binary(
                                                            lists:reverse(Pend)
                                                        ),
                                                        {
                                                            [G, Pb | Res],
                                                            [],
                                                            W0 + Gw,
                                                            false
                                                        }
                                                end
                                        end
                                    end,
                                    {Result, Pending, W, false},
                                    pi_utils:graphemes(Portion)
                                ),
                            case Stop of
                                true ->
                                    {
                                        iolist_to_binary(
                                            lists:reverse(Result1)
                                        ),
                                        W1
                                    };
                                false ->
                                    truncate_fragment_complex(
                                        Text,
                                        MaxWidth,
                                        Result1,
                                        Pending1,
                                        W1,
                                        End
                                    )
                            end
                    end
            end
    end.

tab_terminated_chunk(Text, I, N) -> tab_chunk(Text, I, N, I).

tab_chunk(Text, End, N, Start) ->
    case
        End < N andalso binary:at(Text, End) =/= 16#09 andalso
            pi_ansi:ansi_code_length(Text, End) =:= 0
    of
        true -> tab_chunk(Text, End + 1, N, Start);
        false -> {End, binary_part(Text, Start, End - Start)}
    end.

finalize_truncated_result(
    Prefix, PrefixWidth, Ellipsis, EllipsisWidth, MaxWidth, Pad
) ->
    Reset = <<"\e[0m">>,
    Visible = PrefixWidth + EllipsisWidth,
    Result =
        case Ellipsis of
            <<>> -> <<Prefix/binary, Reset/binary>>;
            _ -> <<Prefix/binary, Reset/binary, Ellipsis/binary, Reset/binary>>
        end,
    case Pad of
        true ->
            <<Result/binary,
                (binary:copy(<<" ">>, max(0, MaxWidth - Visible)))/binary>>;
        false ->
            Result
    end.

truncate_to_width(Text, MaxWidth) -> truncate_to_width(Text, MaxWidth, []).

truncate_to_width(Text, MaxWidth, Opts) ->
    Ellipsis = opt(ellipsis, Opts, <<"...">>),
    Pad = opt(pad, Opts, false),
    case true of
        _ when MaxWidth =< 0 ->
            <<>>;
        _ when Text =:= <<>> ->
            case Pad of
                true -> binary:copy(<<" ">>, MaxWidth);
                false -> <<>>
            end;
        _ ->
            EllipsisWidth = pi_utils:visible_width(Ellipsis),
            case true of
                _ when EllipsisWidth >= MaxWidth ->
                    TextWidth = pi_utils:visible_width(Text),
                    case TextWidth =< MaxWidth of
                        true ->
                            case Pad of
                                true ->
                                    <<Text/binary,
                                        (binary:copy(
                                            <<" ">>, MaxWidth - TextWidth
                                        ))/binary>>;
                                false ->
                                    Text
                            end;
                        false ->
                            {Clipped, ClippedWidth} = truncate_fragment_to_width(
                                Ellipsis, MaxWidth
                            ),
                            case ClippedWidth =:= 0 of
                                true ->
                                    case Pad of
                                        true -> binary:copy(<<" ">>, MaxWidth);
                                        false -> <<>>
                                    end;
                                false ->
                                    finalize_truncated_result(
                                        <<>>,
                                        0,
                                        Clipped,
                                        ClippedWidth,
                                        MaxWidth,
                                        Pad
                                    )
                            end
                    end;
                _ ->
                    case pi_ansi:is_printable_ascii(Text) of
                        true ->
                            case byte_size(Text) =< MaxWidth of
                                true ->
                                    case Pad of
                                        true ->
                                            <<Text/binary,
                                                (binary:copy(
                                                    <<" ">>,
                                                    MaxWidth - byte_size(Text)
                                                ))/binary>>;
                                        false ->
                                            Text
                                    end;
                                false ->
                                    Target = MaxWidth - EllipsisWidth,
                                    finalize_truncated_result(
                                        binary_part(Text, 0, Target),
                                        Target,
                                        Ellipsis,
                                        EllipsisWidth,
                                        MaxWidth,
                                        Pad
                                    )
                            end;
                        false ->
                            truncate_to_width_complex(
                                Text, MaxWidth, Ellipsis, EllipsisWidth, Pad
                            )
                    end
            end
    end.

truncate_to_width_complex(Text, MaxWidth, Ellipsis, EllipsisWidth, Pad) ->
    TargetWidth = MaxWidth - EllipsisWidth,
    HasAnsi = binary:match(Text, <<16#1B>>) =/= nomatch,
    HasTabs = binary:match(Text, <<"\t">>) =/= nomatch,
    {Kept, KeptWidth, Visible, Overflowed, Exhausted} =
        case not HasAnsi andalso not HasTabs of
            true ->
                {KeptL, _Cont, KeptW, Vis, Ovf} =
                    lists:foldl(
                        fun(G, {K, Cont, KW, V, O}) ->
                            case O of
                                true ->
                                    {K, Cont, KW, V, O};
                                false ->
                                    Gw = pi_utils:cluster_width(G),
                                    {K1, Cont1, KW1} =
                                        case
                                            Cont andalso KW + Gw =< TargetWidth
                                        of
                                            true -> {[G | K], true, KW + Gw};
                                            false -> {K, false, KW}
                                        end,
                                    V1 = V + Gw,
                                    {K1, Cont1, KW1, V1, V1 > MaxWidth}
                            end
                        end,
                        {[], true, 0, 0, false},
                        pi_utils:graphemes(Text)
                    ),
                {KeptL, KeptW, Vis, Ovf, not Ovf};
            false ->
                N = byte_size(Text),
                {Kl, _Pend, _Cont, KWl, Vl, Ovfl, I} =
                    trunc_complex_walk(
                        Text,
                        N,
                        TargetWidth,
                        MaxWidth,
                        [],
                        [],
                        true,
                        0,
                        0,
                        0,
                        false
                    ),
                {Kl, KWl, Vl, Ovfl, not Ovfl andalso I >= N}
        end,
    case not Overflowed andalso Exhausted of
        true ->
            case Pad of
                true ->
                    <<Text/binary,
                        (binary:copy(<<" ">>, max(0, MaxWidth - Visible)))/binary>>;
                false ->
                    Text
            end;
        false ->
            finalize_truncated_result(
                iolist_to_binary(lists:reverse(Kept)),
                KeptWidth,
                Ellipsis,
                EllipsisWidth,
                MaxWidth,
                Pad
            )
    end.

trunc_complex_walk(
    Text,
    N,
    TargetWidth,
    MaxWidth,
    Kept,
    Pending,
    Contiguous,
    KeptWidth,
    Visible,
    I,
    Stop
) ->
    case Stop orelse I >= N of
        true ->
            {Kept, Pending, Contiguous, KeptWidth, Visible, Visible > MaxWidth,
                I};
        false ->
            case pi_ansi:ansi_code_length(Text, I) of
                Len when Len > 0 ->
                    trunc_complex_walk(
                        Text,
                        N,
                        TargetWidth,
                        MaxWidth,
                        Kept,
                        [binary_part(Text, I, Len) | Pending],
                        Contiguous,
                        KeptWidth,
                        Visible,
                        I + Len,
                        Stop
                    );
                _ ->
                    case binary:at(Text, I) =:= 16#09 of
                        true ->
                            {K1, P1, C1, KW1} =
                                case
                                    Contiguous andalso
                                        KeptWidth + 3 =< TargetWidth
                                of
                                    true ->
                                        {
                                            [
                                                $\t,
                                                iolist_to_binary(
                                                    lists:reverse(Pending)
                                                )
                                                | Kept
                                            ],
                                            [],
                                            true,
                                            KeptWidth + 3
                                        };
                                    false ->
                                        {Kept, [], false, KeptWidth}
                                end,
                            V1 = Visible + 3,
                            case V1 > MaxWidth of
                                true ->
                                    {K1, P1, C1, KW1, V1, true, I};
                                false ->
                                    trunc_complex_walk(
                                        Text,
                                        N,
                                        TargetWidth,
                                        MaxWidth,
                                        K1,
                                        P1,
                                        C1,
                                        KW1,
                                        V1,
                                        I + 1,
                                        false
                                    )
                            end;
                        false ->
                            {End, Portion} = tab_terminated_chunk(Text, I, N),
                            {K1, P1, C1, KW1, V1, S1} =
                                lists:foldl(
                                    fun(G, {K, P, C, KW, V, S}) ->
                                        case S of
                                            true ->
                                                {K, P, C, KW, V, S};
                                            false ->
                                                Gw = pi_utils:cluster_width(G),
                                                {K1a, P1a, C1a, KW1a} =
                                                    case
                                                        C andalso
                                                            KW + Gw =<
                                                                TargetWidth
                                                    of
                                                        true ->
                                                            {
                                                                [
                                                                    G,
                                                                    iolist_to_binary(
                                                                        lists:reverse(
                                                                            P
                                                                        )
                                                                    )
                                                                    | K
                                                                ],
                                                                [],
                                                                true,
                                                                KW + Gw
                                                            };
                                                        false ->
                                                            {K, [], false, KW}
                                                    end,
                                                V1a = V + Gw,
                                                {K1a, P1a, C1a, KW1a, V1a,
                                                    V1a > MaxWidth}
                                        end
                                    end,
                                    {Kept, Pending, Contiguous, KeptWidth,
                                        Visible, Stop},
                                    pi_utils:graphemes(Portion)
                                ),
                            trunc_complex_walk(
                                Text,
                                N,
                                TargetWidth,
                                MaxWidth,
                                K1,
                                P1,
                                C1,
                                KW1,
                                V1,
                                End,
                                S1
                            )
                    end
            end
    end.

opt(Key, Opts, Default) ->
    case lists:keyfind(Key, 1, Opts) of
        {Key, Value} -> Value;
        false -> Default
    end.
