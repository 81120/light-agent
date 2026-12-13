-module(pi_word_navigation).

-export([
    is_word_like_segment/1,
    last_punctuation_index/1,
    first_punctuation_index/1,
    find_word_backward/2,
    find_word_forward/2
]).

-spec is_word_like_segment(binary()) -> boolean().
-spec last_punctuation_index(binary()) -> non_neg_integer() | nil.
-spec first_punctuation_index(binary()) -> non_neg_integer() | nil.
-spec find_word_backward(binary(), non_neg_integer()) -> non_neg_integer().
-spec find_word_forward(binary(), non_neg_integer()) -> non_neg_integer().

is_word_like_segment(Segment) ->
    case re:run(Segment, "[\\p{L}\\p{N}]", [unicode]) of
        nomatch -> false;
        _ -> true
    end.

last_punctuation_index(Segment) ->
    last_punct_loop(Segment, 0, nil).

last_punct_loop(<<B, Rest/binary>>, I, Best) ->
    Best1 =
        case pi_utils:is_punctuation_char(<<B>>) of
            true -> I;
            false -> Best
        end,
    last_punct_loop(Rest, I + 1, Best1);
last_punct_loop(<<>>, _I, Best) ->
    Best.

first_punctuation_index(Segment) ->
    first_punct_loop(Segment, 0).

first_punct_loop(<<B, Rest/binary>>, I) ->
    case pi_utils:is_punctuation_char(<<B>>) of
        true -> I;
        false -> first_punct_loop(Rest, I + 1)
    end;
first_punct_loop(<<>>, _I) ->
    nil.

find_word_backward(_Text, Cursor) when Cursor =< 0 ->
    0;
find_word_backward(Text, Cursor) ->
    BeforeCursor = binary_part(Text, 0, Cursor),
    Segments = lists:reverse(pi_utils:words(BeforeCursor)),
    {NewCursor, Segments1} =
        skip_while_back(Segments, Cursor, fun pi_utils:is_whitespace_char/1),
    case Segments1 of
        [] ->
            NewCursor;
        [Last | _] ->
            case is_word_like_segment(Last) of
                true ->
                    case last_punctuation_index(Last) of
                        nil -> NewCursor - byte_size(Last);
                        I -> NewCursor - (byte_size(Last) - (I + 1))
                    end;
                false ->
                    {NC, _} =
                        skip_while_back(
                            Segments1,
                            NewCursor,
                            fun(S) ->
                                not is_word_like_segment(S) andalso
                                    not pi_utils:is_whitespace_char(S)
                            end
                        ),
                    NC
            end
    end.

find_word_forward(Text, Cursor) ->
    N = byte_size(Text),
    case Cursor >= N of
        true ->
            N;
        false ->
            AfterCursor = binary_part(Text, Cursor, N - Cursor),
            Segments = pi_utils:words(AfterCursor),
            {NewCursor, Segments1} =
                skip_while_fwd(
                    Segments, Cursor, fun pi_utils:is_whitespace_char/1
                ),
            case Segments1 of
                [] ->
                    NewCursor;
                [Next | _] ->
                    case is_word_like_segment(Next) of
                        true ->
                            case first_punctuation_index(Next) of
                                nil -> NewCursor + byte_size(Next);
                                I -> NewCursor + I
                            end;
                        false ->
                            {NC, _} =
                                skip_while_fwd(
                                    Segments1,
                                    NewCursor,
                                    fun(S) ->
                                        not is_word_like_segment(S) andalso
                                            not pi_utils:is_whitespace_char(S)
                                    end
                                ),
                            NC
                    end
            end
    end.

skip_while_back([S | Rest], Cursor, Pred) ->
    case Pred(S) of
        true -> skip_while_back(Rest, Cursor - byte_size(S), Pred);
        false -> {Cursor, [S | Rest]}
    end;
skip_while_back([], Cursor, _Pred) ->
    {Cursor, []}.

skip_while_fwd([S | Rest], Cursor, Pred) ->
    case Pred(S) of
        true -> skip_while_fwd(Rest, Cursor + byte_size(S), Pred);
        false -> {Cursor, [S | Rest]}
    end;
skip_while_fwd([], Cursor, _Pred) ->
    {Cursor, []}.
