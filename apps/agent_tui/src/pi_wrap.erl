-module(pi_wrap).

-export([
    split_into_tokens_with_ansi/1,
    break_long_word/3,
    wrap_single_line/2,
    wrap_text_with_ansi/2
]).

-spec split_into_tokens_with_ansi(binary()) -> [binary()].
-spec break_long_word(binary(), pos_integer(), pi_ansi_tracker:tracker()) ->
    {[binary()], pi_ansi_tracker:tracker()}.
-spec wrap_single_line(binary(), pos_integer()) -> [binary()].
-spec wrap_text_with_ansi(binary(), pos_integer()) -> [binary()].

split_into_tokens_with_ansi(Text) ->
    {Tokens0, Current0, Pending0, _Kind} =
        split_tokens(Text, 0, [], [], [], none),
    Pending = iolist_to_binary(lists:reverse(Pending0)),
    {Tokens1, Current1} =
        case Pending =/= <<>> of
            true ->
                case Current0 =/= [] of
                    true ->
                        {Tokens0, [Pending | Current0]};
                    false ->
                        case Tokens0 of
                            [Last | Rest] ->
                                {
                                    [<<Last/binary, Pending/binary>> | Rest],
                                    Current0
                                };
                            [] ->
                                {Tokens0, [Pending | Current0]}
                        end
                end;
            false ->
                {Tokens0, Current0}
        end,
    Current = iolist_to_binary(lists:reverse(Current1)),
    Tokens2 =
        case Current =/= <<>> of
            true -> [Current | Tokens1];
            false -> Tokens1
        end,
    lists:reverse(Tokens2).

split_tokens(Text, I, Tokens, Current, Pending, Kind) ->
    N = byte_size(Text),
    case I >= N of
        true ->
            {Tokens, Current, Pending, Kind};
        false ->
            case pi_ansi:ansi_code_length(Text, I) of
                Len when Len > 0 ->
                    split_tokens(
                        Text,
                        I + Len,
                        Tokens,
                        Current,
                        [binary_part(Text, I, Len) | Pending],
                        Kind
                    );
                _ ->
                    {ChunkEnd, Chunk} = pi_ansi:plain_chunk(Text, I, N),
                    Ascii = pi_ansi:is_printable_ascii(Chunk),
                    Segments =
                        case Ascii of
                            true -> [<<C>> || <<C>> <= Chunk];
                            false -> pi_utils:graphemes(Chunk)
                        end,
                    {Tokens1, Current1, Pending1, Kind1} =
                        lists:foldl(
                            fun(Segment, {Tok, Cur, Pend, Kd}) ->
                                SegmentIsSpace = Segment =:= <<" ">>,
                                case
                                    not Ascii andalso not SegmentIsSpace andalso
                                        pi_utils:cjk_break(Segment)
                                of
                                    true ->
                                        {Tok1, Cur1} = flush_current(Tok, Cur),
                                        PendingBin = iolist_to_binary(
                                            lists:reverse(Pend)
                                        ),
                                        Cur2 = [PendingBin | Cur1],
                                        Token = iolist_to_binary(
                                            lists:reverse([Segment | Cur2])
                                        ),
                                        {[Token | Tok1], [], [], none};
                                    false ->
                                        SegmentKind =
                                            case SegmentIsSpace of
                                                true -> space;
                                                false -> word
                                            end,
                                        {Tok1, Cur1} =
                                            case
                                                Cur =/= [] andalso
                                                    kind_differs(
                                                        Kd, SegmentKind
                                                    )
                                            of
                                                true -> flush_current(Tok, Cur);
                                                false -> {Tok, Cur}
                                            end,
                                        PendingBin = iolist_to_binary(
                                            lists:reverse(Pend)
                                        ),
                                        Cur2 = [Segment, PendingBin | Cur1],
                                        {Tok1, Cur2, [], SegmentKind}
                                end
                            end,
                            {Tokens, Current, Pending, Kind},
                            Segments
                        ),
                    split_tokens(
                        Text, ChunkEnd, Tokens1, Current1, Pending1, Kind1
                    )
            end
    end.

flush_current(Tokens, []) ->
    {Tokens, []};
flush_current(Tokens, Current) ->
    {[iolist_to_binary(lists:reverse(Current)) | Tokens], []}.

kind_differs(space, word) -> true;
kind_differs(word, space) -> true;
kind_differs(_, _) -> false.

break_long_word(Word, Width, Tracker) ->
    Current0 = [pi_ansi_tracker:tracker_active_codes(Tracker)],
    {Lines0, Current1, _CurrentWidth, Tracker1} =
        break_word(Word, 0, [], Current0, 0, Width, Tracker),
    CurrentBin = iolist_to_binary(lists:reverse(Current1)),
    Lines1 =
        case CurrentBin =/= <<>> of
            true -> [CurrentBin | Lines0];
            false -> Lines0
        end,
    Lines =
        case lists:reverse(Lines1) of
            [] -> [<<>>];
            Ls -> Ls
        end,
    {Lines, Tracker1}.

break_word(Word, I, Lines, Current, CurrentWidth, Width, Tracker) ->
    N = byte_size(Word),
    case I >= N of
        true ->
            {Lines, Current, CurrentWidth, Tracker};
        false ->
            case pi_ansi:ansi_code_length(Word, I) of
                Len when Len > 0 ->
                    Code = binary_part(Word, I, Len),
                    break_word(
                        Word,
                        I + Len,
                        Lines,
                        [Code | Current],
                        CurrentWidth,
                        Width,
                        pi_ansi_tracker:tracker_process(Tracker, Code)
                    );
                _ ->
                    {End, Portion} = pi_ansi:plain_chunk(Word, I, N),
                    {Lines1, Current1, CurrentWidth1, Tracker1} =
                        break_graphemes(
                            pi_utils:graphemes(Portion),
                            Lines,
                            Current,
                            CurrentWidth,
                            Width,
                            Tracker
                        ),
                    break_word(
                        Word,
                        End,
                        Lines1,
                        Current1,
                        CurrentWidth1,
                        Width,
                        Tracker1
                    )
            end
    end.

break_graphemes([], Lines, Current, CurrentWidth, _Width, Tracker) ->
    {Lines, Current, CurrentWidth, Tracker};
break_graphemes([G | Rest], Lines, Current, CurrentWidth, Width, Tracker) ->
    Gw = pi_utils:cluster_width(G),
    case CurrentWidth + Gw > Width of
        true ->
            Reset = pi_ansi_tracker:tracker_line_end_reset(Tracker),
            Current1 =
                case Reset =/= <<>> of
                    true -> [Reset | Current];
                    false -> Current
                end,
            Line = iolist_to_binary(lists:reverse(Current1)),
            Current2 = [pi_ansi_tracker:tracker_active_codes(Tracker)],
            break_graphemes(
                Rest, [Line | Lines], [G | Current2], Gw, Width, Tracker
            );
        false ->
            break_graphemes(
                Rest, Lines, [G | Current], CurrentWidth + Gw, Width, Tracker
            )
    end.

wrap_single_line(<<>>, _Width) ->
    [<<>>];
wrap_single_line(Line, Width) ->
    case pi_utils:visible_width(Line) =< Width of
        true ->
            [Line];
        false ->
            Tokens = split_into_tokens_with_ansi(Line),
            {Wrapped0, Current0, _Tracker} =
                wrap_tokens(
                    Tokens, Width, pi_ansi_tracker:tracker_create(), [], [], 0
                ),
            CurrentBin = iolist_to_binary(lists:reverse(Current0)),
            Wrapped1 =
                case CurrentBin =/= <<>> of
                    true -> [CurrentBin | Wrapped0];
                    false -> Wrapped0
                end,
            case lists:reverse(Wrapped1) of
                [] -> [<<>>];
                Ls -> [pi_utils:trim_end(L) || L <- Ls]
            end
    end.

wrap_tokens([], _Width, Tracker, Wrapped, Current, _CurrentLen) ->
    {Wrapped, Current, Tracker};
wrap_tokens([Token | Rest], Width, Tracker, Wrapped, Current, CurrentLen) ->
    TokenLen = pi_utils:visible_width(Token),
    IsWs = pi_utils:is_whitespace_token(Token),
    case TokenLen > Width andalso not IsWs of
        true ->
            Wrapped1 =
                case Current of
                    [] ->
                        Wrapped;
                    _ ->
                        Trimmed = pi_utils:trim_end(
                            iolist_to_binary(lists:reverse(Current))
                        ),
                        Reset = pi_ansi_tracker:tracker_line_end_reset(Tracker),
                        [<<Trimmed/binary, Reset/binary>> | Wrapped]
                end,
            {Broken, Tracker1} = break_long_word(Token, Width, Tracker),
            {Wrapped2, Current1} = push_broken(Broken, Wrapped1),
            CurrentLen1 = pi_utils:visible_width(
                iolist_to_binary(lists:reverse(Current1))
            ),
            wrap_tokens(Rest, Width, Tracker1, Wrapped2, Current1, CurrentLen1);
        false ->
            Total = CurrentLen + TokenLen,
            case true of
                _ when Total > Width andalso CurrentLen > 0 ->
                    LineToWrap0 = pi_utils:trim_end(
                        iolist_to_binary(lists:reverse(Current))
                    ),
                    {LineToWrap, Tracker1} =
                        case IsWs of
                            true ->
                                {
                                    <<LineToWrap0/binary,
                                        (pi_ansi:extract_ansi_codes(Token))/binary>>,
                                    pi_ansi_tracker:update_tracker_from_text(
                                        Token, Tracker
                                    )
                                };
                            false ->
                                {LineToWrap0, Tracker}
                        end,
                    Reset = pi_ansi_tracker:tracker_line_end_reset(Tracker1),
                    Wrapped1 = [<<LineToWrap/binary, Reset/binary>> | Wrapped],
                    {Current1, CurrentLen1, Tracker2} =
                        case IsWs of
                            true ->
                                {
                                    [
                                        pi_ansi_tracker:tracker_active_codes(
                                            Tracker1
                                        )
                                    ],
                                    0,
                                    Tracker1
                                };
                            false ->
                                {
                                    [
                                        Token,
                                        pi_ansi_tracker:tracker_active_codes(
                                            Tracker1
                                        )
                                    ],
                                    TokenLen,
                                    pi_ansi_tracker:update_tracker_from_text(
                                        Token, Tracker1
                                    )
                                }
                        end,
                    wrap_tokens(
                        Rest, Width, Tracker2, Wrapped1, Current1, CurrentLen1
                    );
                _ when IsWs andalso Total > Width ->
                    Tracker1 = pi_ansi_tracker:update_tracker_from_text(
                        Token, Tracker
                    ),
                    wrap_tokens(
                        Rest,
                        Width,
                        Tracker1,
                        Wrapped,
                        [pi_ansi:extract_ansi_codes(Token) | Current],
                        CurrentLen
                    );
                _ ->
                    Tracker1 = pi_ansi_tracker:update_tracker_from_text(
                        Token, Tracker
                    ),
                    wrap_tokens(
                        Rest,
                        Width,
                        Tracker1,
                        Wrapped,
                        [Token | Current],
                        CurrentLen + TokenLen
                    )
            end
    end.

push_broken([], Wrapped) -> {Wrapped, []};
push_broken([Last], Wrapped) -> {Wrapped, [Last]};
push_broken([L | Rest], Wrapped) -> push_broken(Rest, [L | Wrapped]).

wrap_text_with_ansi(<<>>, _Width) ->
    [<<>>];
wrap_text_with_ansi(Text, Width) ->
    {Result, _Tracker} =
        lists:foldl(
            fun(InputLine, {Res, Tracker}) ->
                Prefix =
                    case Res of
                        [] -> <<>>;
                        _ -> pi_ansi_tracker:tracker_active_codes(Tracker)
                    end,
                Wrapped = wrap_single_line(
                    <<Prefix/binary, InputLine/binary>>, Width
                ),
                Tracker1 = pi_ansi_tracker:update_tracker_from_text(
                    InputLine, Tracker
                ),
                {Res ++ Wrapped, Tracker1}
            end,
            {[], pi_ansi_tracker:tracker_create()},
            pi_utils:split_lines(Text)
        ),
    case Result of
        [] -> [<<>>];
        Ls -> Ls
    end.
