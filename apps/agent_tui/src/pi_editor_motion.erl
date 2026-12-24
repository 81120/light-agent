-module(pi_editor_motion).

-export([
    move_cursor/3,
    page_scroll/3,
    jump_to_char/3,
    is_on_first_visual_line/1,
    is_on_last_visual_line/1
]).

-spec move_cursor(map(), integer(), integer()) -> map().
-spec page_scroll(map(), -1 | 1, pi_env:env()) -> map().
-spec jump_to_char(map(), binary(), forward | backward) -> map().
-spec is_on_first_visual_line(map()) -> boolean().
-spec is_on_last_visual_line(map()) -> boolean().

do_move_to_visual_line(S, VisualLines, CurrentVisualLine, TargetVisualLine) ->
    CurrentVl = lists:nth(CurrentVisualLine + 1, VisualLines),
    TargetVl = lists:nth(TargetVisualLine + 1, VisualLines),
    CursorCol = maps:get(cursor_col, S),
    CurrentVisualCol =
        case maps:get(snapped_from_cursor_col, S) of
            nil ->
                CursorCol - maps:get(start_col, CurrentVl);
            SnappedCol ->
                VlIndex = find_visual_line_at(
                    VisualLines, maps:get(logical_line, CurrentVl), SnappedCol
                ),
                SnappedCol -
                    maps:get(start_col, lists:nth(VlIndex + 1, VisualLines))
        end,
    IsLastSourceSegment =
        CurrentVisualLine =:= length(VisualLines) - 1 orelse
            maps:get(
                logical_line, lists:nth(CurrentVisualLine + 2, VisualLines)
            ) =/=
                maps:get(logical_line, CurrentVl),
    SourceMaxVisualCol =
        case IsLastSourceSegment of
            true -> maps:get(length, CurrentVl);
            false -> max(0, maps:get(length, CurrentVl) - 1)
        end,
    IsLastTargetSegment =
        TargetVisualLine =:= length(VisualLines) - 1 orelse
            maps:get(logical_line, lists:nth(TargetVisualLine + 2, VisualLines)) =/=
                maps:get(logical_line, TargetVl),
    TargetMaxVisualCol =
        case IsLastTargetSegment of
            true -> maps:get(length, TargetVl);
            false -> max(0, maps:get(length, TargetVl) - 1)
        end,
    {MoveToVisualCol, S1} =
        compute_vertical_move_column(
            S, CurrentVisualCol, SourceMaxVisualCol, TargetMaxVisualCol
        ),
    S2 = S1#{cursor_line := maps:get(logical_line, TargetVl)},
    TargetCol = maps:get(start_col, TargetVl) + MoveToVisualCol,
    LogicalLine = pi_editor_util:get_line(S2, maps:get(logical_line, TargetVl)),
    S3 = S2#{cursor_col := min(TargetCol, byte_size(LogicalLine))},
    Segments = pi_editor_util:indexed_graphemes(LogicalLine),
    {S4, Continued} = iterate_move_segments(
        S3, VisualLines, CurrentVisualLine, TargetVisualLine, Segments, TargetVl
    ),
    case
        Continued andalso
            lists:all(
                fun({SegIndex, Seg}) ->
                    byte_size(Seg) =< 1 orelse
                        maps:get(cursor_col, S4) >= SegIndex + byte_size(Seg) orelse
                        SegIndex > maps:get(cursor_col, S4)
                end,
                Segments
            )
    of
        true -> S4#{snapped_from_cursor_col := nil};
        false -> S4
    end.

iterate_move_segments(S, _Vls, _Cur, _Tgt, [], _TargetVl) ->
    {S, true};
iterate_move_segments(S, Vls, Cur, Tgt, [{SegIndex, Seg} | Rest], TargetVl) ->
    CursorCol = maps:get(cursor_col, S),
    case true of
        _ when SegIndex > CursorCol ->
            {S, true};
        _ when byte_size(Seg) =< 1 ->
            iterate_move_segments(S, Vls, Cur, Tgt, Rest, TargetVl);
        _ when CursorCol < SegIndex + byte_size(Seg) ->
            IsContinuation = SegIndex < maps:get(start_col, TargetVl),
            IsMovingDown = Tgt > Cur,
            case IsContinuation andalso IsMovingDown of
                true ->
                    SegEnd = SegIndex + byte_size(Seg),
                    Next = advance_while(
                        Tgt + 1,
                        length(Vls),
                        fun(I) ->
                            Vl = lists:nth(I + 1, Vls),
                            maps:get(logical_line, Vl) =:=
                                maps:get(logical_line, TargetVl) andalso
                                maps:get(start_col, Vl) < SegEnd
                        end
                    ),
                    case Next < length(Vls) of
                        true ->
                            {do_move_to_visual_line(S, Vls, Cur, Next), false};
                        false ->
                            iterate_move_segments(
                                S, Vls, Cur, Tgt, Rest, TargetVl
                            )
                    end;
                false ->
                    {
                        S#{
                            snapped_from_cursor_col := CursorCol,
                            cursor_col := SegIndex
                        },
                        false
                    }
            end;
        _ ->
            iterate_move_segments(S, Vls, Cur, Tgt, Rest, TargetVl)
    end.

advance_while(I, Max, Pred) ->
    case I < Max andalso Pred(I) of
        true -> advance_while(I + 1, Max, Pred);
        false -> I
    end.

compute_vertical_move_column(
    S, CurrentVisualCol, SourceMaxVisualCol, TargetMaxVisualCol
) ->
    HasPreferred = maps:get(preferred_visual_col, S) =/= nil,
    CursorInMiddle = CurrentVisualCol < SourceMaxVisualCol,
    TargetTooShort = TargetMaxVisualCol < CurrentVisualCol,
    case not HasPreferred orelse CursorInMiddle of
        true ->
            case TargetTooShort of
                true ->
                    {TargetMaxVisualCol, S#{
                        preferred_visual_col := CurrentVisualCol
                    }};
                false ->
                    {CurrentVisualCol, S#{preferred_visual_col := nil}}
            end;
        false ->
            Preferred = maps:get(preferred_visual_col, S),
            TargetCantFit = TargetMaxVisualCol < Preferred,
            case TargetTooShort orelse TargetCantFit of
                true -> {TargetMaxVisualCol, S};
                false -> {Preferred, S#{preferred_visual_col := nil}}
            end
    end.

build_visual_line_map(S, Width) ->
    Lines = maps:get(lines, S),
    lists:reverse(
        lists:foldl(
            fun({Line, I}, Acc) ->
                LineVisWidth = pi_utils:visible_width(Line),
                case true of
                    _ when Line =:= <<>> ->
                        [pi_editor_util:visual_line(I, 0, 0) | Acc];
                    _ when LineVisWidth =< Width ->
                        [
                            pi_editor_util:visual_line(I, 0, byte_size(Line))
                            | Acc
                        ];
                    _ ->
                        Chunks = pi_editor_util:word_wrap_line(Line, Width),
                        lists:foldl(
                            fun(Chunk, Acc0) ->
                                [
                                    pi_editor_util:visual_line(
                                        I,
                                        maps:get(start_index, Chunk),
                                        maps:get(end_index, Chunk) -
                                            maps:get(start_index, Chunk)
                                    )
                                    | Acc0
                                ]
                            end,
                            Acc,
                            Chunks
                        )
                end
            end,
            [],
            index1(Lines)
        )
    ).

index1(List) ->
    index1(List, 0, []).

index1([], _I, Acc) ->
    lists:reverse(Acc);
index1([H | T], I, Acc) ->
    index1(T, I + 1, [{H, I} | Acc]).

find_visual_line_at(VisualLines, Line, Col) ->
    Result = length(VisualLines) - 1,
    find_vl_loop(VisualLines, Line, Col, 0, Result).

find_vl_loop(VisualLines, _Line, _Col, I, Result) when
    I >= length(VisualLines)
->
    Result;
find_vl_loop(VisualLines, Line, Col, I, Result) ->
    Vl = lists:nth(I + 1, VisualLines),
    case maps:get(logical_line, Vl) =:= Line of
        true ->
            Offset = Col - maps:get(start_col, Vl),
            IsLastSegment =
                I =:= length(VisualLines) - 1 orelse
                    maps:get(logical_line, lists:nth(I + 2, VisualLines)) =/=
                        maps:get(logical_line, Vl),
            case
                Offset >= 0 andalso
                    (Offset < maps:get(length, Vl) orelse
                        (IsLastSegment andalso Offset =:= maps:get(length, Vl)))
            of
                true -> I;
                false -> find_vl_loop(VisualLines, Line, Col, I + 1, Result)
            end;
        false ->
            find_vl_loop(VisualLines, Line, Col, I + 1, Result)
    end.

find_current_visual_line(S, VisualLines) ->
    find_visual_line_at(
        VisualLines, maps:get(cursor_line, S), maps:get(cursor_col, S)
    ).

move_cursor(S, DeltaLine, DeltaCol) ->
    VisualLines = build_visual_line_map(S, maps:get(last_width, S)),
    CurrentVisualLine = find_current_visual_line(S, VisualLines),
    S1 =
        case DeltaLine =/= 0 of
            false ->
                S;
            true ->
                Target = CurrentVisualLine + DeltaLine,
                case Target >= 0 andalso Target < length(VisualLines) of
                    true ->
                        do_move_to_visual_line(
                            S, VisualLines, CurrentVisualLine, Target
                        );
                    false ->
                        S
                end
        end,
    case DeltaCol =/= 0 of
        false ->
            S1;
        true ->
            CurrentLine = pi_editor_util:get_line(
                S1, maps:get(cursor_line, S1)
            ),
            CursorCol = maps:get(cursor_col, S1),
            CursorLine1 = maps:get(cursor_line, S1),
            LinesCount1 = length(maps:get(lines, S1)),
            case true of
                _ when DeltaCol > 0 ->
                    case true of
                        _ when CursorCol < byte_size(CurrentLine) ->
                            AfterCursor = binary_part(
                                CurrentLine,
                                CursorCol,
                                byte_size(CurrentLine) - CursorCol
                            ),
                            GL =
                                case pi_utils:graphemes(AfterCursor) of
                                    [First | _] -> byte_size(First);
                                    [] -> 1
                                end,
                            pi_editor_util:set_cursor_col(S1, CursorCol + GL);
                        _ when CursorLine1 < LinesCount1 - 1 ->
                            pi_editor_util:set_cursor_col(
                                S1#{cursor_line := CursorLine1 + 1}, 0
                            );
                        _ ->
                            Cvl = lists:nth(CurrentVisualLine + 1, VisualLines),
                            S1#{
                                preferred_visual_col := CursorCol -
                                    maps:get(start_col, Cvl)
                            }
                    end;
                _ ->
                    case true of
                        _ when CursorCol > 0 ->
                            BeforeCursor = binary_part(
                                CurrentLine, 0, CursorCol
                            ),
                            GL =
                                case
                                    lists:reverse(
                                        pi_utils:graphemes(BeforeCursor)
                                    )
                                of
                                    [Last | _] -> byte_size(Last);
                                    [] -> 1
                                end,
                            pi_editor_util:set_cursor_col(S1, CursorCol - GL);
                        _ when CursorLine1 > 0 ->
                            S2 = S1#{cursor_line := CursorLine1 - 1},
                            pi_editor_util:set_cursor_col(
                                S2,
                                byte_size(
                                    pi_editor_util:get_line(
                                        S2, maps:get(cursor_line, S2)
                                    )
                                )
                            );
                        _ ->
                            S1
                    end
            end
    end.

page_scroll(S, Direction, Env) ->
    PageSize = max(5, (maps:get(rows, Env) * 3) div 10),
    VisualLines = build_visual_line_map(S, maps:get(last_width, S)),
    CurrentVisualLine = find_current_visual_line(S, VisualLines),
    Target = max(
        0,
        min(length(VisualLines) - 1, CurrentVisualLine + Direction * PageSize)
    ),
    do_move_to_visual_line(S, VisualLines, CurrentVisualLine, Target).

jump_to_char(S, Char, Direction) ->
    IsForward = Direction =:= forward,
    C = binary:at(Char, 0),
    LineCount = length(maps:get(lines, S)),
    EndIndex =
        case IsForward of
            true -> LineCount;
            false -> -1
        end,
    Step =
        case IsForward of
            true -> 1;
            false -> -1
        end,
    jump_loop(S, C, IsForward, EndIndex, Step, maps:get(cursor_line, S)).

jump_loop(S, _C, _IsForward, EndIndex, _Step, LineIdx) when
    LineIdx =:= EndIndex
->
    S;
jump_loop(S, C, IsForward, EndIndex, Step, LineIdx) ->
    Line = pi_editor_util:get_line(S, LineIdx),
    IsCurrentLine = LineIdx =:= maps:get(cursor_line, S),
    CursorCol = maps:get(cursor_col, S),
    SearchFrom =
        case IsCurrentLine of
            true ->
                case IsForward of
                    true -> CursorCol + 1;
                    false -> CursorCol - 1
                end;
            false ->
                case IsForward of
                    true -> 0;
                    false -> byte_size(Line) - 1
                end
        end,
    Idx =
        case IsForward of
            true ->
                index_of_char_from(Line, C, SearchFrom);
            false ->
                case SearchFrom < 0 of
                    true -> nil;
                    false -> last_index_of_char_before(Line, C, SearchFrom)
                end
        end,
    case Idx of
        nil -> jump_loop(S, C, IsForward, EndIndex, Step, LineIdx + Step);
        I -> pi_editor_util:set_cursor_col(S#{cursor_line := LineIdx}, I)
    end.

index_of_char_from(S, C, From0) ->
    From = max(0, From0),
    N = byte_size(S),
    case From >= N of
        true ->
            nil;
        false ->
            case binary:at(S, From) of
                C -> From;
                _ -> index_of_char_from(S, C, From + 1)
            end
    end.

last_index_of_char_before(S, C, Before) ->
    last_loop(S, C, min(byte_size(S) - 1, Before)).

last_loop(_S, _C, I) when I < 0 -> nil;
last_loop(S, C, I) ->
    case binary:at(S, I) of
        C -> I;
        _ -> last_loop(S, C, I - 1)
    end.

is_on_first_visual_line(S) ->
    VisualLines = build_visual_line_map(S, maps:get(last_width, S)),
    find_current_visual_line(S, VisualLines) =:= 0.

is_on_last_visual_line(S) ->
    VisualLines = build_visual_line_map(S, maps:get(last_width, S)),
    find_current_visual_line(S, VisualLines) =:= length(VisualLines) - 1.
