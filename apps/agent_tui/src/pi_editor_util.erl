-module(pi_editor_util).

-export([
    indexed_graphemes/1,
    word_wrap_line/2,
    get_line/2,
    set_cursor_col/2,
    normalize_text/1,
    replace_at/3,
    visual_line/3
]).

-spec indexed_graphemes(binary()) -> [{non_neg_integer(), binary()}].
-spec word_wrap_line(binary(), integer()) -> [map()].
-spec get_line(map(), integer()) -> binary().
-spec set_cursor_col(map(), integer()) -> map().
-spec normalize_text(binary()) -> binary().
-spec replace_at([term()], non_neg_integer(), term()) -> [term()].
-spec visual_line(non_neg_integer(), non_neg_integer(), non_neg_integer()) ->
    map().

indexed_graphemes(Line) ->
    indexed_graphemes_loop(pi_utils:graphemes(Line), 0, []).

indexed_graphemes_loop([], _Pos, Acc) ->
    lists:reverse(Acc);
indexed_graphemes_loop([G | Rest], Pos, Acc) ->
    indexed_graphemes_loop(Rest, Pos + byte_size(G), [{Pos, G} | Acc]).

word_wrap_line(Line, MaxWidth) ->
    case true of
        _ when Line =:= <<>> orelse MaxWidth =< 0 ->
            [text_chunk(<<>>, 0, 0)];
        _ ->
            LineWidth = pi_utils:visible_width(Line),
            case true of
                _ when LineWidth =< MaxWidth ->
                    [text_chunk(Line, 0, byte_size(Line))];
                _ ->
                    Segments = indexed_graphemes(Line),
                    wrap_loop(Segments, Line, MaxWidth, [], 0, 0, -1, 0)
            end
    end.

wrap_loop(
    [], Line, _MaxWidth, Chunks, ChunkStart, _CurrentWidth, _WrapOpp, _OppW
) ->
    Chunk = text_chunk(
        binary_part(Line, ChunkStart, byte_size(Line) - ChunkStart),
        ChunkStart,
        byte_size(Line)
    ),
    lists:reverse([Chunk | Chunks]);
wrap_loop(
    [{CharIndex, Grapheme} | Rest],
    Line,
    MaxWidth,
    Chunks,
    ChunkStart,
    CurrentWidth,
    WrapOppIndex,
    WrapOppWidth
) ->
    GWidth = pi_utils:visible_width(Grapheme),
    IsWs = pi_utils:is_whitespace_char(Grapheme),
    {Chunks1, ChunkStart1, CurrentWidth1, WrapOppIndex1} =
        case CurrentWidth + GWidth > MaxWidth of
            true ->
                case
                    WrapOppIndex >= 0 andalso
                        CurrentWidth - WrapOppWidth + GWidth =< MaxWidth
                of
                    true ->
                        Chunk = text_chunk(
                            binary_part(
                                Line, ChunkStart, WrapOppIndex - ChunkStart
                            ),
                            ChunkStart,
                            WrapOppIndex
                        ),
                        {
                            [Chunk | Chunks],
                            WrapOppIndex,
                            CurrentWidth - WrapOppWidth,
                            -1
                        };
                    false ->
                        case ChunkStart < CharIndex of
                            true ->
                                Chunk = text_chunk(
                                    binary_part(
                                        Line, ChunkStart, CharIndex - ChunkStart
                                    ),
                                    ChunkStart,
                                    CharIndex
                                ),
                                {[Chunk | Chunks], CharIndex, 0, -1};
                            false ->
                                {Chunks, ChunkStart, CurrentWidth, -1}
                        end
                end;
            false ->
                {Chunks, ChunkStart, CurrentWidth, WrapOppIndex}
        end,
    CurrentWidth2 = CurrentWidth1 + GWidth,
    {WrapOppIndex2, WrapOppWidth2} =
        case Rest of
            [{NextIndex, NextGrapheme} | _] ->
                NextIsWs = pi_utils:is_whitespace_char(NextGrapheme),
                case true of
                    _ when IsWs andalso not NextIsWs ->
                        {NextIndex, CurrentWidth2};
                    _ ->
                        case not IsWs andalso not NextIsWs of
                            true ->
                                IsCjk = pi_utils:cjk_break(Grapheme),
                                NextIsCjk = pi_utils:cjk_break(NextGrapheme),
                                case IsCjk orelse NextIsCjk of
                                    true -> {NextIndex, CurrentWidth2};
                                    false -> {WrapOppIndex1, WrapOppWidth}
                                end;
                            false ->
                                {WrapOppIndex1, WrapOppWidth}
                        end
                end;
            [] ->
                {WrapOppIndex1, WrapOppWidth}
        end,
    wrap_loop(
        Rest,
        Line,
        MaxWidth,
        Chunks1,
        ChunkStart1,
        CurrentWidth2,
        WrapOppIndex2,
        WrapOppWidth2
    ).

get_line(S, I) ->
    Lines = maps:get(lines, S),
    case I >= 0 andalso I < length(Lines) of
        true -> lists:nth(I + 1, Lines);
        false -> <<>>
    end.

set_cursor_col(S, Col) ->
    S#{
        cursor_col := Col,
        preferred_visual_col := nil,
        snapped_from_cursor_col := nil
    }.

normalize_text(Text) ->
    T1 = binary:replace(Text, <<"\r">>, <<"\n">>, [global]),
    binary:replace(T1, <<"\t">>, <<"    ">>, [global]).

text_chunk(Text, StartIndex, EndIndex) ->
    #{text => Text, start_index => StartIndex, end_index => EndIndex}.

visual_line(LogicalLine, StartCol, Length) ->
    #{logical_line => LogicalLine, start_col => StartCol, length => Length}.

replace_at(List, Index, Value) ->
    {Before, [_Old | After]} = lists:split(Index, List),
    Before ++ [Value | After].
