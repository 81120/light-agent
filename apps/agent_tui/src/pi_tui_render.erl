-module(pi_tui_render).

-include("pi_tui.hrl").

-export([do_render/1]).

-spec do_render(pi_tui:state()) -> pi_tui:state().

do_render(S) ->
    case S#state.stopped of
        true ->
            S;
        false ->
            pi_env:clear_updates(),
            S1 = do_render_frame(S),
            pi_tui:flush_render_updates(S1)
    end.

do_render_frame(S0) ->
    S = S0#state{last_render_ns = erlang:monotonic_time()},
    Term = S#state.terminal,
    Width = pi_terminal:columns(Term),
    Height = pi_terminal:rows(Term),
    WidthChanged =
        S#state.previous_width =/= 0 andalso
            S#state.previous_width =/= Width,
    HeightChanged =
        S#state.previous_height =/= 0 andalso
            S#state.previous_height =/= Height,
    PreviousBufferLength =
        case S#state.previous_height > 0 of
            true ->
                S#state.previous_viewport_top +
                    S#state.previous_height;
            false ->
                Height
        end,
    PrevViewportTop =
        case HeightChanged of
            true -> max(0, PreviousBufferLength - Height);
            false -> S#state.previous_viewport_top
        end,
    {NewLines0, S1} = render_children(S, Width),
    NewLines1 = [pi_tui:strip_osc133_prefix(L) || L <- NewLines0],
    NewLines2 = pi_tui:resolve_fake_cursors(
        NewLines1, S1#state.show_hardware_cursor
    ),
    {CursorPos, NewLines3} = pi_tui:extract_cursor_position(NewLines2, Height),
    NewLines = pi_tui:apply_line_resets(NewLines3),
    Ctx = #{
        terminal => Term,
        width => Width,
        height => Height,
        new_lines => NewLines,
        cursor_pos => CursorPos,
        state => S1
    },
    case S1#state.previous_lines of
        [] when not WidthChanged, not HeightChanged ->
            full_render(Ctx, false);
        _ ->
            case WidthChanged orelse HeightChanged of
                true ->
                    full_render(Ctx, true);
                false ->
                    ClearOnShrink = S1#state.clear_on_shrink,
                    MaxLines = S1#state.max_lines_rendered,
                    case ClearOnShrink andalso length(NewLines) < MaxLines of
                        true -> full_render(Ctx, true);
                        false -> render_diff(Ctx, PrevViewportTop)
                    end
            end
    end.

render_children(S, Width) ->
    Env = pi_tui:make_env(S),
    Lines =
        lists:append(
            [
                pi_env:render_component(Env, Child, max(1, Width))
             || Child <- S#state.children
            ]
        ),
    {Lines, S}.

writer_new() -> {[], 0}.

writer_append({Acc, Size}, Data) ->
    Size1 = Size + byte_size(Data),
    W = {[Data | Acc], Size1},
    case Size1 >= pi_tui:max_render_write_chars() of
        true -> {flushed, W};
        false -> {pending, W}
    end.

writer_flush({Acc, Size}, Terminal) ->
    case Size > 0 of
        true ->
            pi_terminal:write(Terminal, iolist_to_binary(lists:reverse(Acc)));
        false ->
            ok
    end,
    writer_new().

append_writer({Kind, W}, Data) ->
    case writer_append(W, Data) of
        {pending, W1} -> {Kind, W1};
        {flushed, W1} -> {flushed, W1}
    end.

flush_writer({_Kind, W}, Terminal) -> writer_flush(W, Terminal).

full_render(Ctx, Clear) ->
    Term = maps:get(terminal, Ctx),
    Width = maps:get(width, Ctx),
    Height = maps:get(height, Ctx),
    NewLines = maps:get(new_lines, Ctx),
    CursorPos = maps:get(cursor_pos, Ctx),
    S = maps:get(state, Ctx),
    NewCount = length(NewLines),
    S1 = S#state{full_redraw_count = S#state.full_redraw_count + 1},
    W0 = {pending, writer_new()},
    W1 = append_writer(W0, <<"\e[?2026h">>),
    W2 =
        case Clear of
            true -> append_writer(W1, <<"\e[2J\e[H\e[3J">>);
            false -> W1
        end,
    {W3, _} = lists:foldl(
        fun({Line, I}, {W, _}) ->
            W1a =
                case I > 0 of
                    true -> append_writer(W, <<"\r\n">>);
                    false -> W
                end,
            {append_writer(W1a, Line), I}
        end,
        {W2, 0},
        index1(NewLines)
    ),
    W4 = append_writer(W3, <<"\e[?2026l">>),
    _ = flush_writer(W4, Term),
    CursorRow = max(0, NewCount - 1),
    S2 = S1#state{
        cursor_row = CursorRow,
        hardware_cursor_row = CursorRow,
        max_lines_rendered =
            case Clear of
                true -> NewCount;
                false -> max(S1#state.max_lines_rendered, NewCount)
            end
    },
    BufferLength = max(Height, NewCount),
    S3 = S2#state{previous_viewport_top = max(0, BufferLength - Height)},
    S4 = position_hardware_cursor(S3, CursorPos, NewCount),
    S4#state{
        previous_lines = NewLines,
        previous_width = Width,
        previous_height = Height
    }.

render_diff(Ctx, PrevViewportTop0) ->
    NewLines = maps:get(new_lines, Ctx),
    Height = maps:get(height, Ctx),
    S = maps:get(state, Ctx),
    PreviousLines = S#state.previous_lines,
    NewCount = length(NewLines),
    PrevCount = length(PreviousLines),
    {FirstChanged0, LastChanged0} = changed_range(PreviousLines, NewLines),
    AppendedLines = NewCount > PrevCount,
    {FirstChanged, LastChanged} =
        case AppendedLines of
            true ->
                F =
                    case FirstChanged0 of
                        -1 -> PrevCount;
                        _ -> FirstChanged0
                    end,
                {F, NewCount - 1};
            false ->
                {FirstChanged0, LastChanged0}
        end,
    AppendStart =
        AppendedLines andalso FirstChanged =:= PrevCount andalso
            FirstChanged > 0,
    case true of
        _ when FirstChanged =:= -1 ->
            S1 = position_hardware_cursor(
                S, maps:get(cursor_pos, Ctx), NewCount
            ),
            S1#state{
                previous_viewport_top = PrevViewportTop0,
                previous_height = Height
            };
        _ when FirstChanged >= NewCount ->
            render_shrink(Ctx#{
                prev_viewport_top => PrevViewportTop0,
                first_changed => FirstChanged,
                append_start => AppendStart
            });
        _ when FirstChanged < PrevViewportTop0 ->
            full_render(Ctx, true);
        _ ->
            render_partial(Ctx#{
                prev_viewport_top => PrevViewportTop0,
                first_changed => FirstChanged,
                last_changed => LastChanged,
                append_start => AppendStart
            })
    end.

render_shrink(Ctx) ->
    Term = maps:get(terminal, Ctx),
    NewLines = maps:get(new_lines, Ctx),
    Height = maps:get(height, Ctx),
    S = maps:get(state, Ctx),
    NewCount = length(NewLines),
    PrevCount = length(S#state.previous_lines),
    PrevViewportTop = maps:get(prev_viewport_top, Ctx),
    S1 =
        case PrevCount > NewCount of
            false ->
                S;
            true ->
                W0 = {pending, writer_new()},
                TargetRow = max(0, NewCount - 1),
                case TargetRow >= PrevViewportTop of
                    true ->
                        LineDiff =
                            TargetRow - PrevViewportTop -
                                (S#state.hardware_cursor_row -
                                    PrevViewportTop),
                        W1 =
                            case true of
                                _ when LineDiff > 0 ->
                                    append_writer(
                                        W0,
                                        <<"\e[",
                                            (integer_to_binary(LineDiff))/binary,
                                            "B">>
                                    );
                                _ when LineDiff < 0 ->
                                    append_writer(
                                        W0,
                                        <<"\e[",
                                            (integer_to_binary(-LineDiff))/binary,
                                            "A">>
                                    );
                                _ ->
                                    W0
                            end,
                        W2 = append_writer(W1, <<"\r">>),
                        ExtraLines = PrevCount - NewCount,
                        case ExtraLines =< Height of
                            true ->
                                ClearStartOffset =
                                    case NewCount of
                                        0 -> 0;
                                        _ -> 1
                                    end,
                                W3 =
                                    case
                                        ExtraLines > 0 andalso
                                            ClearStartOffset > 0
                                    of
                                        true ->
                                            append_writer(
                                                W2,
                                                <<"\e[",
                                                    (integer_to_binary(
                                                        ClearStartOffset
                                                    ))/binary,
                                                    "B">>
                                            );
                                        false ->
                                            W2
                                    end,
                                W4 = lists:foldl(
                                    fun(I, WAcc) ->
                                        WAcc1 = append_writer(
                                            WAcc, <<"\r\e[2K">>
                                        ),
                                        case I < ExtraLines - 1 of
                                            true ->
                                                append_writer(
                                                    WAcc1, <<"\e[1B">>
                                                );
                                            false ->
                                                WAcc1
                                        end
                                    end,
                                    W3,
                                    lists:seq(0, ExtraLines - 1)
                                ),
                                MoveBack = max(
                                    0, ExtraLines - 1 + ClearStartOffset
                                ),
                                W5 =
                                    case MoveBack > 0 of
                                        true ->
                                            append_writer(
                                                W4,
                                                <<"\e[",
                                                    (integer_to_binary(
                                                        MoveBack
                                                    ))/binary,
                                                    "A">>
                                            );
                                        false ->
                                            W4
                                    end,
                                W6 = append_writer(W5, <<"\e[?2026l">>),
                                _ = flush_writer(W6, Term),
                                S#state{
                                    cursor_row = TargetRow,
                                    hardware_cursor_row = TargetRow
                                };
                            false ->
                                full_render(Ctx, true)
                        end;
                    false ->
                        full_render(Ctx, true)
                end
        end,
    S2 = position_hardware_cursor(S1, maps:get(cursor_pos, Ctx), NewCount),
    S2#state{
        previous_lines = NewLines,
        previous_width = maps:get(width, Ctx),
        previous_height = Height,
        previous_viewport_top = PrevViewportTop
    }.

render_partial(Ctx) ->
    Term = maps:get(terminal, Ctx),
    Width = maps:get(width, Ctx),
    Height = maps:get(height, Ctx),
    NewLines = maps:get(new_lines, Ctx),
    FirstChanged = maps:get(first_changed, Ctx),
    LastChanged = maps:get(last_changed, Ctx),
    AppendStart = maps:get(append_start, Ctx),
    S = maps:get(state, Ctx),
    NewCount = length(NewLines),
    PrevCount = length(S#state.previous_lines),
    PrevViewportTop0 = maps:get(prev_viewport_top, Ctx),
    HardwareCursorRow0 = S#state.hardware_cursor_row,
    W0 = {pending, writer_new()},
    W1 = append_writer(W0, <<"\e[?2026h">>),
    PrevViewportBottom = PrevViewportTop0 + Height - 1,
    MoveTargetRow =
        case AppendStart of
            true -> FirstChanged - 1;
            false -> FirstChanged
        end,
    {W2, PrevViewportTop, ViewportTop, HwCursor} =
        case MoveTargetRow > PrevViewportBottom of
            true ->
                CurrentScreenRow = max(
                    0, min(Height - 1, HardwareCursorRow0 - PrevViewportTop0)
                ),
                MoveToBottom = Height - 1 - CurrentScreenRow,
                WA =
                    case MoveToBottom > 0 of
                        true ->
                            append_writer(
                                W1,
                                <<"\e[",
                                    (integer_to_binary(MoveToBottom))/binary,
                                    "B">>
                            );
                        false ->
                            W1
                    end,
                Scroll = MoveTargetRow - PrevViewportBottom,
                WB = append_writer(WA, pi_tui:repeat(<<"\r\n">>, Scroll)),
                {WB, PrevViewportTop0 + Scroll, PrevViewportTop0 + Scroll,
                    MoveTargetRow};
            false ->
                {W1, PrevViewportTop0, PrevViewportTop0, HardwareCursorRow0}
        end,
    LineDiff = MoveTargetRow - ViewportTop - (HwCursor - PrevViewportTop),
    W3 =
        case true of
            _ when LineDiff > 0 ->
                append_writer(
                    W2, <<"\e[", (integer_to_binary(LineDiff))/binary, "B">>
                );
            _ when LineDiff < 0 ->
                append_writer(
                    W2, <<"\e[", (integer_to_binary(-LineDiff))/binary, "A">>
                );
            _ ->
                W2
        end,
    W4 = append_writer(
        W3,
        case AppendStart of
            true -> <<"\r\n">>;
            false -> <<"\r">>
        end
    ),
    RenderEnd = min(LastChanged, NewCount - 1),
    {W5, WidthExceeded} = render_partial_lines(
        W4, NewLines, FirstChanged, RenderEnd, Width
    ),
    case WidthExceeded of
        nil ->
            ok;
        BadIndex ->
            _ = pi_tui:do_stop(S),
            erlang:error({render_width_exceeded, BadIndex, Width})
    end,
    {FinalCursorRow, W6} =
        case PrevCount > NewCount of
            true ->
                {FCR, WA1} =
                    case RenderEnd < NewCount - 1 of
                        true ->
                            {
                                NewCount - 1,
                                append_writer(
                                    W5,
                                    <<"\e[",
                                        (integer_to_binary(
                                            NewCount - 1 - RenderEnd
                                        ))/binary,
                                        "B">>
                                )
                            };
                        false ->
                            {RenderEnd, W5}
                    end,
                ExtraLines = PrevCount - NewCount,
                WB1 = lists:foldl(
                    fun(_I, WAcc) -> append_writer(WAcc, <<"\r\n\e[2K">>) end,
                    WA1,
                    lists:seq(NewCount, PrevCount - 1)
                ),
                WB2 = append_writer(
                    WB1, <<"\e[", (integer_to_binary(ExtraLines))/binary, "A">>
                ),
                {FCR, WB2};
            false ->
                {RenderEnd, W5}
        end,
    W7 = append_writer(W6, <<"\e[?2026l">>),
    _ = flush_writer(W7, Term),
    S1 = S#state{
        cursor_row = max(0, NewCount - 1),
        hardware_cursor_row = FinalCursorRow,
        max_lines_rendered = max(S#state.max_lines_rendered, NewCount)
    },
    S2 = S1#state{
        previous_viewport_top = max(
            PrevViewportTop, FinalCursorRow - Height + 1
        )
    },
    S3 = position_hardware_cursor(S2, maps:get(cursor_pos, Ctx), NewCount),
    S3#state{
        previous_lines = NewLines,
        previous_width = Width,
        previous_height = Height
    }.

render_partial_lines(W, NewLines, I, RenderEnd, Width) when I =< RenderEnd ->
    Line = lists:nth(I + 1, NewLines),
    case pi_utils:visible_width(Line) > Width of
        true ->
            {W, I};
        false ->
            W1 = append_writer(W, <<"\e[2K">>),
            W2 = append_writer(W1, Line),
            render_partial_lines(W2, NewLines, I + 1, RenderEnd, Width)
    end;
render_partial_lines(W, _NewLines, _I, _RenderEnd, _Width) ->
    {W, nil}.

changed_range(PreviousLines, NewLines) ->
    MaxLines = max(length(NewLines), length(PreviousLines)),
    lists:foldl(
        fun(I, {First, Last}) ->
            OldLine =
                case I < length(PreviousLines) of
                    true -> lists:nth(I + 1, PreviousLines);
                    false -> <<>>
                end,
            NewLine =
                case I < length(NewLines) of
                    true -> lists:nth(I + 1, NewLines);
                    false -> <<>>
                end,
            case OldLine =/= NewLine of
                true ->
                    First1 =
                        case First of
                            -1 -> I;
                            _ -> First
                        end,
                    {First1, I};
                false ->
                    {First, Last}
            end
        end,
        {-1, -1},
        lists:seq(0, MaxLines - 1)
    ).

position_hardware_cursor(S, nil, _TotalLines) ->
    pi_terminal:hide_cursor(S#state.terminal),
    S;
position_hardware_cursor(S, _CursorPos, TotalLines) when TotalLines =< 0 ->
    pi_terminal:hide_cursor(S#state.terminal),
    S;
position_hardware_cursor(S, {Row, Col}, TotalLines) ->
    Term = S#state.terminal,
    TargetRow = max(0, min(Row, TotalLines - 1)),
    TargetCol = max(0, Col),
    RowDelta = TargetRow - S#state.hardware_cursor_row,
    Buf =
        <<
            (case RowDelta > 0 of
                true ->
                    <<"\e[", (integer_to_binary(RowDelta))/binary, "B">>;
                false ->
                    case RowDelta < 0 of
                        true ->
                            <<"\e[", (integer_to_binary(-RowDelta))/binary,
                                "A">>;
                        false ->
                            <<>>
                    end
            end)/binary,
            "\e[",
            (integer_to_binary(TargetCol + 1))/binary,
            "G"
        >>,
    pi_terminal:write(Term, Buf),
    S1 = S#state{hardware_cursor_row = TargetRow},
    case S1#state.show_hardware_cursor of
        true -> pi_terminal:show_cursor(Term);
        false -> pi_terminal:hide_cursor(Term)
    end,
    S1.

index1(List) ->
    index1(List, 0, []).

index1([], _I, Acc) -> lists:reverse(Acc);
index1([H | T], I, Acc) -> index1(T, I + 1, [{H, I} | Acc]).
