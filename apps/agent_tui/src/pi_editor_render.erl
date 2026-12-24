-module(pi_editor_render).

-export([create_scroll_border/3, render/3]).

-spec create_scroll_border(binary(), non_neg_integer(), non_neg_integer()) ->
    binary().
-spec render(map(), integer(), pi_env:env()) -> {[binary()], map()}.

create_scroll_border(Direction, HiddenLineCount, Width) ->
    AvailableWidth = max(0, Width),
    Label =
        <<" ", Direction/binary, " ",
            (integer_to_binary(HiddenLineCount))/binary, " more ">>,
    LabelWidth = pi_utils:visible_width(Label),
    case true of
        _ when LabelWidth + 2 =< AvailableWidth ->
            LeftWidth = (AvailableWidth - LabelWidth) div 2,
            <<
                (repeat(<<16#2500/utf8>>, LeftWidth))/binary,
                Label/binary,
                (repeat(
                    <<16#2500/utf8>>, AvailableWidth - LeftWidth - LabelWidth
                ))/binary
            >>;
        _ ->
            Indicator = <<
                (repeat(<<16#2500/utf8>>, 3))/binary,
                " ",
                Direction/binary,
                " ",
                (integer_to_binary(HiddenLineCount))/binary,
                " more "
            >>,
            Remaining = AvailableWidth - pi_utils:visible_width(Indicator),
            case true of
                _ when Remaining >= 0 ->
                    <<Indicator/binary,
                        (repeat(<<16#2500/utf8>>, Remaining))/binary>>;
                _ ->
                    Ellipsis = binary_part(
                        <<"...">>, 0, min(3, AvailableWidth)
                    ),
                    IndicatorWidth =
                        AvailableWidth - pi_utils:visible_width(Ellipsis),
                    <<
                        (pi_utils:slice_by_column(
                            Indicator, 0, IndicatorWidth, true
                        ))/binary,
                        Ellipsis/binary
                    >>
            end
    end.

layout_text(S, ContentWidth) ->
    case is_editor_empty(S) of
        true ->
            [layout_line(<<>>, true, 0)];
        false ->
            lists:reverse(
                lists:foldl(
                    fun({Line, I}, Acc) ->
                        IsCurrent = I =:= maps:get(cursor_line, S),
                        LineVisWidth = pi_utils:visible_width(Line),
                        case true of
                            _ when LineVisWidth =< ContentWidth ->
                                LL =
                                    case IsCurrent of
                                        true ->
                                            layout_line(
                                                Line,
                                                true,
                                                maps:get(cursor_col, S)
                                            );
                                        false ->
                                            layout_line(Line, false, nil)
                                    end,
                                [LL | Acc];
                            _ ->
                                Chunks = pi_editor_util:word_wrap_line(
                                    Line, ContentWidth
                                ),
                                ChunkCount = length(Chunks),
                                lists:foldl(
                                    fun({Chunk, ChunkIndex}, Acc0) ->
                                        IsLastChunk =
                                            ChunkIndex =:= ChunkCount - 1,
                                        {HasCursor, Adjusted} =
                                            case IsCurrent of
                                                false ->
                                                    {false, 0};
                                                true ->
                                                    CursorPos = maps:get(
                                                        cursor_col, S
                                                    ),
                                                    StartIndex = maps:get(
                                                        start_index, Chunk
                                                    ),
                                                    EndIndex = maps:get(
                                                        end_index, Chunk
                                                    ),
                                                    case true of
                                                        _ when IsLastChunk ->
                                                            {
                                                                CursorPos >=
                                                                    StartIndex,
                                                                CursorPos -
                                                                    StartIndex
                                                            };
                                                        _ ->
                                                            Has =
                                                                CursorPos >=
                                                                    StartIndex andalso
                                                                    CursorPos <
                                                                        EndIndex,
                                                            case Has of
                                                                true ->
                                                                    {true,
                                                                        min(
                                                                            CursorPos -
                                                                                StartIndex,
                                                                            byte_size(
                                                                                maps:get(
                                                                                    text,
                                                                                    Chunk
                                                                                )
                                                                            )
                                                                        )};
                                                                false ->
                                                                    {false, 0}
                                                            end
                                                    end
                                            end,
                                        [
                                            layout_line(
                                                maps:get(text, Chunk),
                                                HasCursor,
                                                cursor_pos_value(
                                                    HasCursor, Adjusted
                                                )
                                            )
                                            | Acc0
                                        ]
                                    end,
                                    Acc,
                                    index1(Chunks)
                                )
                        end
                    end,
                    [],
                    index1(maps:get(lines, S))
                )
            )
    end.

cursor_pos_value(true, Adjusted) -> Adjusted;
cursor_pos_value(false, _Adjusted) -> nil.

render(S, Width, Env) ->
    case
        maps:get(placeholder, S) =/= <<>> andalso
            string:trim(pi_editor:get_text_state(S)) =:= <<>>
    of
        true -> do_render_placeholder(S, Width);
        false -> do_render(S, Width, Env)
    end.

do_render_placeholder(S, Width) ->
    S1 = S#{last_width := max(1, Width - 1), rendered_visible_line_count := 1},
    Ph = pi_truncate:truncate_to_width(maps:get(placeholder, S1), Width, [
        {ellipsis, <<>>}
    ]),
    Marker =
        case maps:get(focused, S1) of
            true -> pi_tui:cursor_marker();
            false -> <<>>
        end,
    Styled =
        case pi_utils:graphemes(Ph) of
            [First | _] ->
                Rest = binary_part(
                    Ph, byte_size(First), byte_size(Ph) - byte_size(First)
                ),
                CursorChar =
                    case maps:get(focused, S1) of
                        true -> pi_tui:render_fake_cursor(First);
                        false -> First
                    end,
                <<Marker/binary, CursorChar/binary, "\e[2m", Rest/binary,
                    "\e[0m">>;
            [] ->
                case maps:get(focused, S1) of
                    true ->
                        <<Marker/binary,
                            (pi_tui:render_fake_cursor(<<" ">>))/binary>>;
                    false ->
                        <<>>
                end
        end,
    Pad = binary:copy(<<" ">>, max(0, Width - pi_utils:visible_width(Styled))),
    {[<<Styled/binary, Pad/binary>>], S1}.

do_render(S, Width, Env) ->
    MaxPadding = max(0, (Width - 1) div 2),
    PaddingX = min(maps:get(padding_x, S), MaxPadding),
    ContentWidth = max(1, Width - PaddingX * 2),
    LayoutWidth = max(
        1,
        ContentWidth -
            (case PaddingX > 0 of
                true -> 0;
                false -> 1
            end)
    ),
    S1 = S#{last_width := LayoutWidth},
    LayoutLines = layout_text(S1, LayoutWidth),
    MaxVisibleLines = max(5, (maps:get(rows, Env) * 3) div 10),
    CursorLineIndex =
        case find_index(fun(LL) -> maps:get(has_cursor, LL) end, LayoutLines) of
            nil -> 0;
            Idx -> Idx
        end,
    ScrollOffsetCurrent = maps:get(scroll_offset, S1),
    ScrollOffset0 =
        case true of
            _ when CursorLineIndex < ScrollOffsetCurrent ->
                CursorLineIndex;
            _ when CursorLineIndex >= ScrollOffsetCurrent + MaxVisibleLines ->
                CursorLineIndex - MaxVisibleLines + 1;
            _ ->
                ScrollOffsetCurrent
        end,
    MaxScrollOffset = max(0, length(LayoutLines) - MaxVisibleLines),
    ScrollOffset = max(0, min(ScrollOffset0, MaxScrollOffset)),
    VisibleLines = [
        LL
     || {LL, I} <- index1(LayoutLines),
        I >= ScrollOffset,
        I < ScrollOffset + MaxVisibleLines
    ],
    S2 = S1#{
        scroll_offset := ScrollOffset,
        rendered_visible_line_count := length(VisibleLines)
    },
    LeftPadding = binary:copy(<<" ">>, PaddingX),
    RightPadding = LeftPadding,
    Result0 =
        case maps:get(show_borders, S2) of
            true -> [render_top_border(S2, Width, ScrollOffset)];
            false -> []
        end,
    EmitCursor = maps:get(focused, S2),
    VisibleRendered = [
        render_layout_line(
            LL, EmitCursor, ContentWidth, LeftPadding, RightPadding
        )
     || LL <- VisibleLines
    ],
    Result1 = Result0 ++ VisibleRendered,
    LinesBelow = length(LayoutLines) - (ScrollOffset + length(VisibleRendered)),
    Result =
        case maps:get(show_borders, S2) of
            true -> Result1 ++ [render_bottom_border(S2, Width, LinesBelow)];
            false -> Result1
        end,
    {Result, S2}.

render_layout_line(
    LayoutLine, EmitCursorMarker, ContentWidth, LeftPadding, RightPadding
) ->
    DisplayText0 = maps:get(text, LayoutLine),
    LineVisibleWidth0 = pi_utils:visible_width(DisplayText0),
    {DisplayText, LineVisibleWidth, CursorInPadding} =
        case
            maps:get(has_cursor, LayoutLine) andalso
                maps:get(cursor_pos, LayoutLine) =/= nil
        of
            false ->
                {DisplayText0, LineVisibleWidth0, false};
            true ->
                CursorPos = maps:get(cursor_pos, LayoutLine),
                Before = binary_part(DisplayText0, 0, CursorPos),
                AfterPart = binary_part(
                    DisplayText0, CursorPos, byte_size(DisplayText0) - CursorPos
                ),
                Marker =
                    case EmitCursorMarker of
                        true -> pi_tui:cursor_marker();
                        false -> <<>>
                    end,
                case byte_size(AfterPart) > 0 of
                    true ->
                        FirstGrapheme =
                            case pi_utils:graphemes(AfterPart) of
                                [G | _] -> G;
                                [] -> <<>>
                            end,
                        RestAfter = binary_part(
                            AfterPart,
                            byte_size(FirstGrapheme),
                            byte_size(AfterPart) - byte_size(FirstGrapheme)
                        ),
                        Cursor = pi_tui:render_fake_cursor(FirstGrapheme),
                        {
                            <<Before/binary, Marker/binary, Cursor/binary,
                                RestAfter/binary>>,
                            LineVisibleWidth0,
                            false
                        };
                    false ->
                        Cursor = pi_tui:render_fake_cursor(<<" ">>),
                        Lw = LineVisibleWidth0 + 1,
                        Cip =
                            Lw > ContentWidth andalso
                                byte_size(LeftPadding) > 0,
                        {
                            <<Before/binary, Marker/binary, Cursor/binary>>,
                            Lw,
                            Cip
                        }
                end
        end,
    Padding = binary:copy(<<" ">>, max(0, ContentWidth - LineVisibleWidth)),
    LineRightPadding =
        case CursorInPadding of
            true -> binary_part(RightPadding, 1, byte_size(RightPadding) - 1);
            false -> RightPadding
        end,
    <<LeftPadding/binary, DisplayText/binary, Padding/binary,
        LineRightPadding/binary>>.

render_top_border(S, Width, HiddenLineCount) ->
    Border =
        case HiddenLineCount > 0 of
            true ->
                create_scroll_border(<<16#2191/utf8>>, HiddenLineCount, Width);
            false ->
                repeat(<<16#2500/utf8>>, Width)
        end,
    (maps:get(border_color, maps:get(theme, S)))(Border).

render_bottom_border(S, Width, HiddenLineCount) ->
    Border =
        case HiddenLineCount > 0 of
            true ->
                create_scroll_border(<<16#2193/utf8>>, HiddenLineCount, Width);
            false ->
                repeat(<<16#2500/utf8>>, Width)
        end,
    (maps:get(border_color, maps:get(theme, S)))(Border).

layout_line(Text, HasCursor, CursorPos) ->
    #{text => Text, has_cursor => HasCursor, cursor_pos => CursorPos}.

repeat(S, N) -> binary:copy(S, max(0, N)).

is_editor_empty(S) ->
    case maps:get(lines, S) of
        [<<>>] -> true;
        _ -> false
    end.

find_index(_Pred, []) ->
    nil;
find_index(Pred, [H | T]) ->
    case Pred(H) of
        true ->
            0;
        false ->
            case find_index(Pred, T) of
                nil -> nil;
                N -> N + 1
            end
    end.

index1(List) ->
    index1(List, 0, []).

index1([], _I, Acc) ->
    lists:reverse(Acc);
index1([H | T], I, Acc) ->
    index1(T, I + 1, [{H, I} | Acc]).
