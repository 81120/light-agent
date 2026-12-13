-module(pi_utils).

-export([
    graphemes/1,
    words/1,
    decode_uchars/1,
    codepoint_width/1,
    is_emoji_ish/1,
    cluster_width/1,
    ascii_visible_width/1,
    visible_width/1,
    cjk_break/1,
    is_whitespace_char/1,
    is_punctuation_char/1,
    parse_sgr_int/1,
    split_lines/1,
    trim_end/1,
    is_whitespace_token/1,
    apply_background_to_line/3,
    normalize_terminal_output/1,
    slice_with_width/4,
    slice_by_column/4,
    index1/1
]).

-spec graphemes(binary()) -> [binary()].
-spec words(binary()) -> [binary()].
-spec decode_uchars(binary()) -> [non_neg_integer()].
-spec codepoint_width(non_neg_integer()) -> non_neg_integer().
-spec is_emoji_ish(non_neg_integer()) -> boolean().
-spec cluster_width(binary()) -> non_neg_integer().
-spec ascii_visible_width(binary()) -> non_neg_integer() | nil.
-spec visible_width(binary()) -> non_neg_integer().
-spec cjk_break(binary()) -> boolean().
-spec is_whitespace_char(binary()) -> boolean().
-spec is_punctuation_char(binary()) -> boolean().
-spec parse_sgr_int(binary()) -> integer() | nil.
-spec split_lines(binary()) -> [binary()].
-spec trim_end(binary()) -> binary().
-spec is_whitespace_token(binary()) -> boolean().
-spec apply_background_to_line(
    binary(),
    non_neg_integer(),
    fun((binary()) -> binary())
) -> binary().
-spec normalize_terminal_output(binary()) -> binary().
-spec slice_with_width(binary(), integer(), integer(), boolean()) ->
    {binary(), non_neg_integer()}.
-spec slice_by_column(binary(), integer(), integer(), boolean()) -> binary().
-spec index1([term()]) -> [{term(), non_neg_integer()}].

-define(WIDTH_CACHE_KEY, agent_tui_width_cache).
-define(WIDTH_CACHE_LIMIT, 512).

graphemes(S) ->
    case S =/= <<>> andalso pi_ansi:is_printable_ascii(S) of
        true ->
            [<<C>> || <<C>> <= S];
        false ->
            L =
                try string:to_graphemes(S) of
                    L0 when is_list(L0) -> L0
                catch
                    _:_ -> binary_bytes(S)
                end,
            [grapheme_to_binary(G) || G <- L]
    end.

grapheme_to_binary(G) when is_binary(G) -> G;
grapheme_to_binary(G) when is_integer(G) -> <<G/utf8>>;
grapheme_to_binary(G) when is_list(G) -> unicode:characters_to_binary(G).

binary_bytes(<<>>) -> [];
binary_bytes(<<C, Rest/binary>>) -> [<<C>> | binary_bytes(Rest)].

words(S) ->
    lists:reverse([W || W <- segment_words(S, []), W =/= <<>>]).

segment_words(<<>>, Acc) ->
    Acc;
segment_words(S, Acc) ->
    {_Class, Chunk, Rest} = word_run(S),
    segment_words(Rest, [Chunk | Acc]).

word_run(S) ->
    {Cp, Rest} = next_codepoint(S),
    Class = word_class(Cp),
    word_run(Rest, Class, [Cp], Class).

word_run(<<>>, Class, Acc, _Initial) ->
    {Class, acc_to_binary(Acc), <<>>};
word_run(S, Class, Acc, Initial) ->
    {Cp, Rest} = next_codepoint(S),
    case word_class(Cp) =:= Class of
        true -> word_run(Rest, Class, [Cp | Acc], Initial);
        false -> {Initial, acc_to_binary(Acc), S}
    end.

word_class(Cp) ->
    case pi_width:whitespace(Cp) of
        true ->
            space;
        false ->
            case letter_or_digit(Cp) of
                true -> word;
                false -> other
            end
    end.

letter_or_digit(Cp) ->
    (Cp >= $a andalso Cp =< $z) orelse (Cp >= $A andalso Cp =< $Z) orelse
        (Cp >= $0 andalso Cp =< $9) orelse Cp > 16#7F.

next_codepoint(<<Cp/utf8, Rest/binary>>) -> {Cp, Rest};
next_codepoint(<<B, Rest/binary>>) -> {B, Rest}.

acc_to_binary(Acc) ->
    iolist_to_binary(lists:reverse([<<Cp/utf8>> || Cp <- Acc])).

decode_uchars(S) ->
    case unicode:characters_to_list(S) of
        L when is_list(L) -> L;
        _ -> []
    end.

codepoint_width(16#09) -> 3;
codepoint_width(Cp) -> pi_width:width(Cp).

is_emoji_ish(Cp) ->
    (Cp >= 16#1F000 andalso Cp =< 16#1FBFF) orelse
        (Cp >= 16#2300 andalso Cp =< 16#23FF) orelse
        (Cp >= 16#2600 andalso Cp =< 16#27BF) orelse
        (Cp >= 16#2B50 andalso Cp =< 16#2B55).

cluster_width(Cluster) ->
    Cps = decode_uchars(Cluster),
    Total = lists:sum([codepoint_width(Cp) || Cp <- Cps]),
    HasJoiner = lists:any(
        fun(Cp) ->
            Cp =:= 16#200D orelse Cp =:= 16#FE0F orelse
                (Cp >= 16#1F1E6 andalso Cp =< 16#1F1FF)
        end,
        Cps
    ),
    case true of
        _ when Total =:= 0 ->
            0;
        _ when HasJoiner ->
            2;
        _ ->
            case Cps of
                [First | [_ | _]] ->
                    case is_emoji_ish(First) of
                        true -> 2;
                        false -> Total
                    end;
                _ ->
                    Total
            end
    end.

ascii_visible_width(S) -> ascii_visible_width(S, 0, 0).

ascii_visible_width(S, I, W) ->
    N = byte_size(S),
    case I >= N of
        true ->
            W;
        false ->
            C = binary:at(S, I),
            case true of
                _ when C >= 16#20 andalso C =< 16#7E ->
                    ascii_visible_width(S, I + 1, W + 1);
                _ when C =:= 16#09 ->
                    ascii_visible_width(S, I + 1, W + 3);
                _ when C =:= 16#1B ->
                    Len = pi_ansi:ansi_code_length(S, I),
                    case Len of
                        0 -> nil;
                        _ -> ascii_visible_width(S, I + Len, W)
                    end;
                _ ->
                    nil
            end
    end.

visible_width(<<>>) ->
    0;
visible_width(Str) ->
    case ascii_visible_width(Str) of
        nil ->
            case width_cache_get(Str) of
                nil ->
                    Width = lists:sum(
                        [
                            cluster_width(G)
                         || G <- graphemes(
                                pi_ansi:strip_terminal_sequences(Str)
                            )
                        ]
                    ),
                    width_cache_put(Str, Width),
                    Width;
                W ->
                    W
            end;
        W ->
            W
    end.

width_cache_get(Str) ->
    case erlang:get(?WIDTH_CACHE_KEY) of
        undefined -> nil;
        {Cache, _Count} -> maps:get(Str, Cache, nil)
    end.

width_cache_put(Str, Width) ->
    {Cache, Count} =
        case erlang:get(?WIDTH_CACHE_KEY) of
            undefined -> {#{}, 0};
            {C, N} -> {C, N}
        end,
    Cache1 =
        case Count >= ?WIDTH_CACHE_LIMIT of
            true -> #{Str => Width};
            false -> Cache#{Str => Width}
        end,
    erlang:put(?WIDTH_CACHE_KEY, {Cache1, Count + 1}),
    ok.

cjk_break(<<Cp/utf8, _/binary>>) -> pi_width:cjk(Cp);
cjk_break(_) -> false.

is_whitespace_char(<<Cp/utf8, _/binary>>) -> pi_width:whitespace(Cp);
is_whitespace_char(_) -> false.

is_punctuation_char(S) ->
    byte_size(S) =:= 1 andalso
        binary:match(<<"(){}[]<>.,;:'\"!?+-=*/\\|&%^$#@~`">>, S) =/= nomatch.

parse_sgr_int(<<>>) ->
    nil;
parse_sgr_int(S) ->
    try binary_to_integer(S) of
        Value ->
            case
                lists:all(
                    fun(C) -> C >= $0 andalso C =< $9 end, binary_to_list(S)
                )
            of
                true -> Value;
                false -> nil
            end
    catch
        _:_ -> nil
    end.

split_lines(Text) ->
    lists:reverse(split_lines(Text, [], [])).

split_lines(<<>>, Cur, Acc) ->
    [iolist_to_binary(lists:reverse(Cur)) | Acc];
split_lines(<<"\n", Rest/binary>>, Cur, Acc) ->
    split_lines(Rest, [], [iolist_to_binary(lists:reverse(Cur)) | Acc]);
split_lines(<<"\r\n", Rest/binary>>, Cur, Acc) ->
    split_lines(Rest, [], [iolist_to_binary(lists:reverse(Cur)) | Acc]);
split_lines(<<"\r", Rest/binary>>, Cur, Acc) ->
    split_lines(Rest, [], [iolist_to_binary(lists:reverse(Cur)) | Acc]);
split_lines(<<C, Rest/binary>>, Cur, Acc) ->
    split_lines(Rest, [C | Cur], Acc).

trim_end(S) ->
    N = byte_size(S),
    case find_trim_end(S, N) of
        K when K =:= N -> S;
        K -> binary_part(S, 0, K)
    end.

find_trim_end(_S, 0) ->
    0;
find_trim_end(S, K) ->
    C = binary:at(S, K - 1),
    case C =:= 16#20 orelse (C >= 16#09 andalso C =< 16#0D) of
        true -> find_trim_end(S, K - 1);
        false -> K
    end.

is_whitespace_token(Token) ->
    whitespace_token_loop(Token, 0).

whitespace_token_loop(Token, I) ->
    N = byte_size(Token),
    case I >= N of
        true ->
            true;
        false ->
            C = binary:at(Token, I),
            case true of
                _ when C =:= 16#1B ->
                    case pi_ansi:ansi_code_length(Token, I) of
                        0 -> false;
                        Len -> whitespace_token_loop(Token, I + Len)
                    end;
                _ when C =:= 16#20 orelse (C >= 16#09 andalso C =< 16#0D) ->
                    whitespace_token_loop(Token, I + 1);
                _ when C < 16#80 ->
                    false;
                _ ->
                    case Token of
                        <<_:(I)/binary, Cp/utf8, Rest/binary>> ->
                            case pi_width:whitespace(Cp) of
                                true -> whitespace_token_loop(Rest, 0);
                                false -> false
                            end;
                        _ ->
                            false
                    end
            end
    end.

apply_background_to_line(Line, Width, BgFn) ->
    Visible = visible_width(Line),
    Padding = max(0, Width - Visible),
    BgFn(<<Line/binary, (binary:copy(<<" ">>, Padding))/binary>>).

normalize_terminal_output(S) ->
    iolist_to_binary(lists:reverse(normalize_output(S, []))).

normalize_output(<<>>, Acc) ->
    Acc;
normalize_output(<<Cp/utf8, Rest/binary>>, Acc) ->
    Acc1 =
        case Cp of
            16#0E33 -> [<<16#0E4D/utf8, 16#0E31/utf8>> | Acc];
            16#0EB3 -> [<<16#0ECD/utf8, 16#0EB2/utf8>> | Acc];
            16#09 -> [<<"   ">> | Acc];
            _ -> [<<Cp/utf8>> | Acc]
        end,
    normalize_output(Rest, Acc1);
normalize_output(<<B, Rest/binary>>, Acc) ->
    normalize_output(Rest, [<<B>> | Acc]).

slice_with_width(Line, StartCol, Length, Strict) ->
    case Length =< 0 of
        true ->
            {<<>>, 0};
        false ->
            EndCol = StartCol + Length,
            N = byte_size(Line),
            {Result, _Pending, ResultWidth, _CurrentCol, _Stop, _I} =
                slice_walk(
                    Line, N, StartCol, EndCol, Strict, [], [], 0, 0, 0, false
                ),
            {iolist_to_binary(lists:reverse(Result)), ResultWidth}
    end.

slice_walk(
    Line,
    N,
    StartCol,
    EndCol,
    Strict,
    Result,
    Pending,
    ResultWidth,
    CurrentCol,
    I,
    Stop
) ->
    case Stop orelse I >= N of
        true ->
            {Result, Pending, ResultWidth, CurrentCol, Stop, I};
        false ->
            case pi_ansi:ansi_code_length(Line, I) of
                Len when Len > 0 ->
                    Code = binary_part(Line, I, Len),
                    {R1, P1} =
                        case
                            CurrentCol >= StartCol andalso CurrentCol < EndCol
                        of
                            true ->
                                {
                                    [
                                        Code,
                                        iolist_to_binary(lists:reverse(Pending))
                                        | Result
                                    ],
                                    []
                                };
                            false ->
                                case
                                    CurrentCol < StartCol andalso
                                        not starts_with(Code, <<"\e_">>)
                                of
                                    true -> {Result, [Code | Pending]};
                                    false -> {Result, Pending}
                                end
                        end,
                    slice_walk(
                        Line,
                        N,
                        StartCol,
                        EndCol,
                        Strict,
                        R1,
                        P1,
                        ResultWidth,
                        CurrentCol,
                        I + Len,
                        Stop
                    );
                _ ->
                    {End, Text} = pi_ansi:plain_chunk(Line, I, N),
                    case pi_ansi:is_printable_ascii(Text) of
                        true ->
                            From = max(0, StartCol - CurrentCol),
                            ToCol = min(byte_size(Text), EndCol - CurrentCol),
                            {R1, P1, RW1} =
                                case ToCol > From of
                                    true ->
                                        Part = binary_part(
                                            Text, From, ToCol - From
                                        ),
                                        {
                                            [
                                                Part,
                                                iolist_to_binary(
                                                    lists:reverse(Pending)
                                                )
                                                | Result
                                            ],
                                            [],
                                            ResultWidth + (ToCol - From)
                                        };
                                    false ->
                                        {Result, Pending, ResultWidth}
                                end,
                            CurrentCol1 = CurrentCol + byte_size(Text),
                            case CurrentCol1 >= EndCol of
                                true ->
                                    {R1, P1, RW1, CurrentCol1, true, End};
                                false ->
                                    slice_walk(
                                        Line,
                                        N,
                                        StartCol,
                                        EndCol,
                                        Strict,
                                        R1,
                                        P1,
                                        RW1,
                                        CurrentCol1,
                                        End,
                                        false
                                    )
                            end;
                        false ->
                            {R1, RW1, CC1, P1, Stop1} =
                                lists:foldl(
                                    fun(G, {R, RW, CC, P, S}) ->
                                        case S of
                                            true ->
                                                {R, RW, CC, P, S};
                                            false ->
                                                Gw = cluster_width(G),
                                                InRange =
                                                    CC >= StartCol andalso
                                                        CC < EndCol,
                                                Fits =
                                                    not Strict orelse
                                                        CC + Gw =< EndCol,
                                                {R1a, RW1a, P1a} =
                                                    case InRange andalso Fits of
                                                        true ->
                                                            {
                                                                [
                                                                    G,
                                                                    iolist_to_binary(
                                                                        lists:reverse(
                                                                            P
                                                                        )
                                                                    )
                                                                    | R
                                                                ],
                                                                RW + Gw,
                                                                []
                                                            };
                                                        false ->
                                                            {R, RW, P}
                                                    end,
                                                CC1a = CC + Gw,
                                                {R1a, RW1a, CC1a, P1a,
                                                    CC1a >= EndCol}
                                        end
                                    end,
                                    {Result, ResultWidth, CurrentCol, Pending,
                                        Stop},
                                    graphemes(Text)
                                ),
                            Stop2 = Stop1 orelse CC1 >= EndCol,
                            slice_walk(
                                Line,
                                N,
                                StartCol,
                                EndCol,
                                Strict,
                                R1,
                                P1,
                                RW1,
                                CC1,
                                End,
                                Stop2
                            )
                    end
            end
    end.

slice_by_column(Line, StartCol, Length, Strict) ->
    {Slice, _Width} = slice_with_width(Line, StartCol, Length, Strict),
    Slice.

starts_with(Bin, Prefix) ->
    byte_size(Bin) >= byte_size(Prefix) andalso
        binary_part(Bin, 0, byte_size(Prefix)) =:= Prefix.

index1(List) ->
    index1(List, 0, []).

index1([], _I, Acc) ->
    lists:reverse(Acc);
index1([H | T], I, Acc) ->
    index1(T, I + 1, [{H, I} | Acc]).
