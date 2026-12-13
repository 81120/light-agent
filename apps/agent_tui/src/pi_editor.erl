-module(pi_editor).

-export([
    init/1,
    new/2, new/3,
    get_padding_x/1,
    set_padding_x/2,
    set_on_submit/2,
    set_on_change/2,
    set_disable_submit/2,
    set_focused/2,
    get_text/1,
    get_text_state/1,
    set_text/2,
    set_text_state/2,
    insert_text_at_cursor/2,
    handle_input/3,
    render/3
]).

-spec init([{atom(), term()}]) -> map().
-spec new(pi_tui:tui(), map()) -> pi_component:component().
-spec new(pi_tui:tui(), map(), [{atom(), term()}]) -> pi_component:component().
-spec get_padding_x(pi_component:component()) -> non_neg_integer().
-spec set_padding_x(pi_component:component(), integer()) -> ok.
-spec set_on_submit(pi_component:component(), fun((binary()) -> any()) | nil) ->
    ok.
-spec set_on_change(pi_component:component(), fun((binary()) -> any()) | nil) ->
    ok.
-spec set_disable_submit(pi_component:component(), boolean()) -> ok.
-spec set_focused(map(), boolean()) -> map().
-spec get_text(pi_component:component()) -> binary().
-spec get_text_state(map()) -> binary().
-spec set_text(pi_component:component(), binary()) -> ok.
-spec set_text_state(map(), binary()) -> map().
-spec insert_text_at_cursor(pi_component:component(), binary()) -> ok.
-spec handle_input(map(), binary(), pi_env:env()) -> map().
-spec render(map(), integer(), pi_env:env()) -> {[binary()], map()}.

-define(PASTE_START, <<"\e[200~">>).
-define(PASTE_END, <<"\e[201~">>).

init(Opts) ->
    #{
        theme => fetch(theme, Opts),
        lines => [<<>>],
        cursor_line => 0,
        cursor_col => 0,
        placeholder => opt(placeholder, Opts, <<>>),
        focused => false,
        padding_x => opt(padding_x, Opts, 0),
        show_borders => opt(show_borders, Opts, true),
        last_width => 80,
        rendered_visible_line_count => 1,
        scroll_offset => 0,
        paste_buffer => <<>>,
        is_in_paste => false,
        jump_mode => nil,
        preferred_visual_col => nil,
        snapped_from_cursor_col => nil,
        on_submit => nil,
        on_change => nil,
        disable_submit => false
    }.

new(Tui, Theme) ->
    new(Tui, Theme, []).

new(Tui, Theme, Opts) ->
    Merged = [{theme, Theme} | [P || P <- Opts, element(1, P) =/= theme]],
    pi_tui:register(Tui, ?MODULE, Merged).

get_padding_x(Component) ->
    maps:get(padding_x, pi_component:state(Component)).

set_padding_x(Component, Padding) ->
    pi_component:update(
        Component,
        fun(S) -> S#{padding_x := max(0, Padding)} end
    ).

set_on_submit(Component, F) ->
    pi_component:update(Component, fun(S) -> S#{on_submit := F} end).

set_on_change(Component, F) ->
    pi_component:update(Component, fun(S) -> S#{on_change := F} end).

set_disable_submit(Component, Disabled) ->
    pi_component:update(
        Component,
        fun(S) -> S#{disable_submit := Disabled} end
    ).

set_focused(State, Focused) ->
    State#{focused := Focused}.

get_text(Component) ->
    get_text_state(pi_component:state(Component)).

get_text_state(State) ->
    join(maps:get(lines, State), <<"\n">>).

set_text(Component, Text) ->
    pi_component:update(
        Component,
        fun(S) -> set_text_state(S, Text) end
    ).

set_text_state(State, Text) ->
    Lines0 = binary:split(pi_editor_util:normalize_text(Text), <<"\n">>, [
        global
    ]),
    Lines =
        case Lines0 of
            [] -> [<<>>];
            _ -> Lines0
        end,
    State1 = State#{
        lines := Lines, cursor_line := length(Lines) - 1, scroll_offset := 0
    },
    pi_editor_util:set_cursor_col(
        State1, byte_size(pi_editor_util:get_line(State1, length(Lines) - 1))
    ).

insert_text_at_cursor(Component, Text) ->
    case byte_size(Text) > 0 of
        true ->
            pi_component:update(
                Component,
                fun(S) -> insert_text_at_cursor_state(S, Text) end
            );
        false ->
            ok
    end.

handle_input(S, Data, Env) ->
    case handle_jump_mode(S, Data) of
        {S1, handled} -> S1;
        {S1, cont} -> handle_input_main(S1, Data, Env)
    end.

handle_jump_mode(#{jump_mode := nil} = S, _Data) ->
    {S, cont};
handle_jump_mode(#{jump_mode := Direction} = S, Data) ->
    case
        pi_keybindings:matches(Data, <<"tui.editor.jumpForward">>) orelse
            pi_keybindings:matches(Data, <<"tui.editor.jumpBackward">>)
    of
        true ->
            {S#{jump_mode := nil}, handled};
        false ->
            Printable =
                case pi_keys:decode_printable_key(Data) of
                    nil ->
                        case
                            byte_size(Data) > 0 andalso binary:at(Data, 0) >= 32
                        of
                            true -> Data;
                            false -> nil
                        end;
                    P0 ->
                        P0
                end,
            case Printable of
                nil -> {S#{jump_mode := nil}, cont};
                P -> {pi_editor_motion:jump_to_char(S, P, Direction), handled}
            end
    end.

handle_input_main(S, Data, Env) ->
    {S1, Data1} =
        case pi_markdown_render:find_sub(Data, ?PASTE_START, 0) of
            nil ->
                {S, Data};
            _ ->
                {
                    S#{is_in_paste := true, paste_buffer := <<>>},
                    binary:replace(Data, ?PASTE_START, <<>>, [global])
                }
        end,
    case maps:get(is_in_paste, S1) of
        true ->
            PasteBuffer = <<(maps:get(paste_buffer, S1))/binary, Data1/binary>>,
            case pi_markdown_render:find_sub(PasteBuffer, ?PASTE_END, 0) of
                nil ->
                    S1#{paste_buffer := PasteBuffer};
                EndIndex ->
                    PasteContent = binary_part(PasteBuffer, 0, EndIndex),
                    S2 =
                        case byte_size(PasteContent) > 0 of
                            true -> handle_paste(S1, PasteContent);
                            false -> S1
                        end,
                    Remaining = binary_part(
                        PasteBuffer,
                        EndIndex + byte_size(?PASTE_END),
                        byte_size(PasteBuffer) - EndIndex -
                            byte_size(?PASTE_END)
                    ),
                    S3 = S2#{is_in_paste := false, paste_buffer := <<>>},
                    case byte_size(Remaining) > 0 of
                        true -> handle_input(S3, Remaining, Env);
                        false -> S3
                    end
            end;
        false ->
            handle_input_dispatch(S1, Data1, Env)
    end.

handle_input_dispatch(S, Data, Env) ->
    Checks =
        [
            {pi_keybindings:matches(Data, <<"tui.input.copy">>), fun(S1) ->
                S1
            end},
            {
                pi_keybindings:matches(Data, <<"tui.editor.deleteToLineEnd">>),
                fun(S1) -> notify_change(delete_to_end_of_line(S1)) end
            },
            {
                pi_keybindings:matches(
                    Data, <<"tui.editor.deleteToLineStart">>
                ),
                fun(S1) -> notify_change(delete_to_start_of_line(S1)) end
            },
            {
                pi_keybindings:matches(
                    Data, <<"tui.editor.deleteWordBackward">>
                ),
                fun(S1) -> notify_change(delete_word_backwards(S1)) end
            },
            {
                pi_keybindings:matches(
                    Data, <<"tui.editor.deleteWordForward">>
                ),
                fun(S1) -> notify_change(delete_word_forward(S1)) end
            },
            {
                pi_keybindings:matches(
                    Data, <<"tui.editor.deleteCharBackward">>
                ) orelse
                    pi_keys:matches_key(Data, <<"shift+backspace">>),
                fun(S1) -> notify_change(handle_backspace(S1)) end
            },
            {
                pi_keybindings:matches(Data, <<"tui.editor.deleteCharForward">>) orelse
                    pi_keys:matches_key(Data, <<"shift+delete">>),
                fun(S1) -> notify_change(handle_forward_delete(S1)) end
            },
            {
                pi_keybindings:matches(Data, <<"tui.editor.cursorLineStart">>),
                fun move_to_line_start/1
            },
            {
                pi_keybindings:matches(Data, <<"tui.editor.cursorLineEnd">>),
                fun move_to_line_end/1
            },
            {
                pi_keybindings:matches(Data, <<"tui.editor.cursorWordLeft">>),
                fun move_word_backwards/1
            },
            {
                pi_keybindings:matches(Data, <<"tui.editor.cursorWordRight">>),
                fun move_word_forwards/1
            },
            {is_new_line_input(Data), fun(S1) ->
                notify_change(add_new_line(S1))
            end},
            {
                pi_keybindings:matches(Data, <<"tui.input.submit">>),
                fun handle_submit_input/1
            },
            {
                pi_keybindings:matches(Data, <<"tui.editor.cursorUp">>),
                fun handle_cursor_up/1
            },
            {
                pi_keybindings:matches(Data, <<"tui.editor.cursorDown">>),
                fun handle_cursor_down/1
            },
            {pi_keybindings:matches(Data, <<"tui.editor.cursorRight">>), fun(
                S1
            ) ->
                pi_editor_motion:move_cursor(S1, 0, 1)
            end},
            {pi_keybindings:matches(Data, <<"tui.editor.cursorLeft">>), fun(S1) ->
                pi_editor_motion:move_cursor(S1, 0, -1)
            end},
            {pi_keybindings:matches(Data, <<"tui.editor.pageUp">>), fun(S1) ->
                pi_editor_motion:page_scroll(S1, -1, Env)
            end},
            {pi_keybindings:matches(Data, <<"tui.editor.pageDown">>), fun(S1) ->
                pi_editor_motion:page_scroll(S1, 1, Env)
            end},
            {pi_keybindings:matches(Data, <<"tui.editor.jumpForward">>), fun(
                S1
            ) ->
                S1#{jump_mode := forward}
            end},
            {pi_keybindings:matches(Data, <<"tui.editor.jumpBackward">>), fun(
                S1
            ) ->
                S1#{jump_mode := backward}
            end},
            {pi_keys:matches_key(Data, <<"shift+space">>), fun(S1) ->
                notify_change(insert_character(S1, <<" ">>))
            end}
        ],
    case run_first(Checks, S) of
        {ok, Result} ->
            Result;
        none ->
            case pi_keys:decode_printable_key(Data) of
                nil ->
                    case byte_size(Data) > 0 andalso binary:at(Data, 0) >= 32 of
                        true -> notify_change(insert_character(S, Data));
                        false -> S
                    end;
                Printable ->
                    notify_change(insert_character(S, Printable))
            end
    end.

run_first([], _S) -> none;
run_first([{true, Fun} | _], S) -> {ok, Fun(S)};
run_first([{false, _Fun} | Rest], S) -> run_first(Rest, S).

handle_submit_input(S) ->
    case maps:get(disable_submit, S) of
        true ->
            S;
        false ->
            CurrentLine = pi_editor_util:get_line(S, maps:get(cursor_line, S)),
            CursorCol = maps:get(cursor_col, S),
            case
                CursorCol > 0 andalso
                    binary:at(CurrentLine, CursorCol - 1) =:= $\\
            of
                true ->
                    S1 = notify_change(handle_backspace(S)),
                    S2 = add_new_line(S1),
                    notify_change(S2);
                false ->
                    submit_value(S)
            end
    end.

handle_cursor_up(S) ->
    case pi_editor_motion:is_on_first_visual_line(S) of
        true ->
            case is_editor_empty(S) orelse maps:get(cursor_col, S) =:= 0 of
                true -> S;
                false -> move_to_line_start(S)
            end;
        false ->
            pi_editor_motion:move_cursor(S, -1, 0)
    end.

handle_cursor_down(S) ->
    case pi_editor_motion:is_on_last_visual_line(S) of
        true -> move_to_line_end(S);
        false -> pi_editor_motion:move_cursor(S, 1, 0)
    end.

is_new_line_input(Data) ->
    pi_keybindings:matches(Data, <<"tui.input.newLine">>) orelse
        (byte_size(Data) > 1 andalso binary:at(Data, 0) =:= 10) orelse
        Data =:= <<"\e\r">> orelse
        Data =:= <<"\e[13;2~">> orelse
        (byte_size(Data) > 1 andalso binary:match(Data, <<16#1B>>) =/= nomatch andalso
            binary:match(Data, <<"\r">>) =/= nomatch) orelse
        Data =:= <<"\n">>.

notify_change(S) ->
    case maps:get(on_change, S) of
        F when is_function(F) -> F(get_text_state(S));
        nil -> ok
    end,
    S.

is_editor_empty(S) ->
    case maps:get(lines, S) of
        [<<>>] -> true;
        _ -> false
    end.

insert_character(S, Char) ->
    Line = pi_editor_util:get_line(S, maps:get(cursor_line, S)),
    CursorCol = maps:get(cursor_col, S),
    Before = binary_part(Line, 0, CursorCol),
    AfterPart = binary_part(Line, CursorCol, byte_size(Line) - CursorCol),
    Lines = pi_editor_util:replace_at(
        maps:get(lines, S),
        maps:get(cursor_line, S),
        <<Before/binary, Char/binary, AfterPart/binary>>
    ),
    pi_editor_util:set_cursor_col(
        S#{lines := Lines}, CursorCol + byte_size(Char)
    ).

handle_paste(S, PastedText) ->
    CleanText = pi_editor_util:normalize_text(PastedText),
    Filtered0 = iolist_to_binary(
        [
            G
         || G <- pi_utils:graphemes(CleanText),
            byte_size(G) > 0 andalso
                (binary:at(G, 0) =:= $\n orelse binary:at(G, 0) >= 32)
        ]
    ),
    Filtered =
        case
            byte_size(Filtered0) > 0 andalso
                lists:member(binary:at(Filtered0, 0), [$/, $~, $.])
        of
            true ->
                CurrentLine = pi_editor_util:get_line(
                    S, maps:get(cursor_line, S)
                ),
                CursorCol = maps:get(cursor_col, S),
                CharBefore =
                    case CursorCol > 0 of
                        true -> binary:at(CurrentLine, CursorCol - 1);
                        false -> nil
                    end,
                case is_word_char(CharBefore) of
                    true -> <<" ", Filtered0/binary>>;
                    false -> Filtered0
                end;
            false ->
                Filtered0
        end,
    insert_text_at_cursor_state(S, Filtered).

is_word_char(nil) -> false;
is_word_char(C) when C >= $a, C =< $z -> true;
is_word_char(C) when C >= $A, C =< $Z -> true;
is_word_char(C) when C >= $0, C =< $9 -> true;
is_word_char(_) -> false.

add_new_line(S) ->
    CurrentLine = pi_editor_util:get_line(S, maps:get(cursor_line, S)),
    CursorCol = maps:get(cursor_col, S),
    Before = binary_part(CurrentLine, 0, CursorCol),
    AfterPart = binary_part(
        CurrentLine, CursorCol, byte_size(CurrentLine) - CursorCol
    ),
    Lines0 = pi_editor_util:replace_at(
        maps:get(lines, S), maps:get(cursor_line, S), Before
    ),
    Lines = insert_at(Lines0, maps:get(cursor_line, S) + 1, AfterPart),
    S1 = S#{lines := Lines, cursor_line := maps:get(cursor_line, S) + 1},
    pi_editor_util:set_cursor_col(S1, 0).

submit_value(S) ->
    Result = string:trim(get_text_state(S)),
    S1 = S#{
        lines := [<<>>], cursor_line := 0, cursor_col := 0, scroll_offset := 0
    },
    S2 = notify_change(S1),
    case maps:get(on_submit, S2) of
        F when is_function(F) -> F(Result);
        nil -> ok
    end,
    S2.

handle_backspace(S) ->
    CursorCol = maps:get(cursor_col, S),
    CursorLine = maps:get(cursor_line, S),
    case true of
        _ when CursorCol > 0 ->
            Line = pi_editor_util:get_line(S, CursorLine),
            BeforeCursor = binary_part(Line, 0, CursorCol),
            GraphemeLength =
                case lists:reverse(pi_utils:graphemes(BeforeCursor)) of
                    [Last | _] -> byte_size(Last);
                    [] -> 1
                end,
            Before = binary_part(Line, 0, CursorCol - GraphemeLength),
            AfterPart = binary_part(
                Line, CursorCol, byte_size(Line) - CursorCol
            ),
            Lines = pi_editor_util:replace_at(
                maps:get(lines, S),
                CursorLine,
                <<Before/binary, AfterPart/binary>>
            ),
            pi_editor_util:set_cursor_col(
                S#{lines := Lines}, CursorCol - GraphemeLength
            );
        _ when CursorLine > 0 ->
            CurrentLine = pi_editor_util:get_line(S, CursorLine),
            PreviousLine = pi_editor_util:get_line(S, CursorLine - 1),
            Lines0 = pi_editor_util:replace_at(
                maps:get(lines, S),
                CursorLine - 1,
                <<PreviousLine/binary, CurrentLine/binary>>
            ),
            Lines = delete_at(Lines0, CursorLine),
            S1 = S#{lines := Lines, cursor_line := CursorLine - 1},
            pi_editor_util:set_cursor_col(S1, byte_size(PreviousLine));
        _ ->
            S
    end.

handle_forward_delete(S) ->
    CursorLine = maps:get(cursor_line, S),
    CursorCol = maps:get(cursor_col, S),
    CurrentLine = pi_editor_util:get_line(S, CursorLine),
    LineCount = length(maps:get(lines, S)),
    case true of
        _ when CursorCol < byte_size(CurrentLine) ->
            AfterCursor = binary_part(
                CurrentLine, CursorCol, byte_size(CurrentLine) - CursorCol
            ),
            GraphemeLength =
                case pi_utils:graphemes(AfterCursor) of
                    [First | _] -> byte_size(First);
                    [] -> 1
                end,
            Before = binary_part(CurrentLine, 0, CursorCol),
            AfterPart = binary_part(
                CurrentLine,
                CursorCol + GraphemeLength,
                byte_size(CurrentLine) - CursorCol - GraphemeLength
            ),
            S#{
                lines := pi_editor_util:replace_at(
                    maps:get(lines, S),
                    CursorLine,
                    <<Before/binary, AfterPart/binary>>
                )
            };
        _ when CursorLine < LineCount - 1 ->
            NextLine = pi_editor_util:get_line(S, CursorLine + 1),
            Lines0 = pi_editor_util:replace_at(
                maps:get(lines, S),
                CursorLine,
                <<CurrentLine/binary, NextLine/binary>>
            ),
            S#{lines := delete_at(Lines0, CursorLine + 1)};
        _ ->
            S
    end.

move_to_line_start(S) -> pi_editor_util:set_cursor_col(S, 0).

move_to_line_end(S) ->
    pi_editor_util:set_cursor_col(
        S, byte_size(pi_editor_util:get_line(S, maps:get(cursor_line, S)))
    ).

delete_to_start_of_line(S) ->
    CursorLine = maps:get(cursor_line, S),
    CursorCol = maps:get(cursor_col, S),
    CurrentLine = pi_editor_util:get_line(S, CursorLine),
    case true of
        _ when CursorCol > 0 ->
            Lines = pi_editor_util:replace_at(
                maps:get(lines, S),
                CursorLine,
                binary_part(
                    CurrentLine, CursorCol, byte_size(CurrentLine) - CursorCol
                )
            ),
            pi_editor_util:set_cursor_col(S#{lines := Lines}, 0);
        _ when CursorLine > 0 ->
            PreviousLine = pi_editor_util:get_line(S, CursorLine - 1),
            Lines0 = pi_editor_util:replace_at(
                maps:get(lines, S),
                CursorLine - 1,
                <<PreviousLine/binary, CurrentLine/binary>>
            ),
            Lines = delete_at(Lines0, CursorLine),
            S1 = S#{lines := Lines, cursor_line := CursorLine - 1},
            pi_editor_util:set_cursor_col(S1, byte_size(PreviousLine));
        _ ->
            S
    end.

delete_to_end_of_line(S) ->
    CursorLine = maps:get(cursor_line, S),
    CursorCol = maps:get(cursor_col, S),
    CurrentLine = pi_editor_util:get_line(S, CursorLine),
    LineCount = length(maps:get(lines, S)),
    case true of
        _ when CursorCol < byte_size(CurrentLine) ->
            S#{
                lines := pi_editor_util:replace_at(
                    maps:get(lines, S),
                    CursorLine,
                    binary_part(CurrentLine, 0, CursorCol)
                )
            };
        _ when CursorLine < LineCount - 1 ->
            NextLine = pi_editor_util:get_line(S, CursorLine + 1),
            Lines0 = pi_editor_util:replace_at(
                maps:get(lines, S),
                CursorLine,
                <<CurrentLine/binary, NextLine/binary>>
            ),
            S#{lines := delete_at(Lines0, CursorLine + 1)};
        _ ->
            S
    end.

delete_word_backwards(S) ->
    CursorLine = maps:get(cursor_line, S),
    CursorCol = maps:get(cursor_col, S),
    case true of
        _ when CursorCol =:= 0 ->
            case CursorLine > 0 of
                true ->
                    CurrentLine = pi_editor_util:get_line(S, CursorLine),
                    PreviousLine = pi_editor_util:get_line(S, CursorLine - 1),
                    Lines0 = pi_editor_util:replace_at(
                        maps:get(lines, S),
                        CursorLine - 1,
                        <<PreviousLine/binary, CurrentLine/binary>>
                    ),
                    Lines = delete_at(Lines0, CursorLine),
                    S1 = S#{lines := Lines, cursor_line := CursorLine - 1},
                    pi_editor_util:set_cursor_col(S1, byte_size(PreviousLine));
                false ->
                    S
            end;
        _ ->
            CurrentLine = pi_editor_util:get_line(S, CursorLine),
            DeleteFrom = pi_word_navigation:find_word_backward(
                CurrentLine, CursorCol
            ),
            Lines = pi_editor_util:replace_at(
                maps:get(lines, S),
                CursorLine,
                <<
                    (binary_part(CurrentLine, 0, DeleteFrom))/binary,
                    (binary_part(
                        CurrentLine,
                        CursorCol,
                        byte_size(CurrentLine) - CursorCol
                    ))/binary
                >>
            ),
            pi_editor_util:set_cursor_col(S#{lines := Lines}, DeleteFrom)
    end.

delete_word_forward(S) ->
    CursorLine = maps:get(cursor_line, S),
    CursorCol = maps:get(cursor_col, S),
    CurrentLine = pi_editor_util:get_line(S, CursorLine),
    case true of
        _ when CursorCol >= byte_size(CurrentLine) ->
            case CursorLine < length(maps:get(lines, S)) - 1 of
                true ->
                    NextLine = pi_editor_util:get_line(S, CursorLine + 1),
                    Lines0 = pi_editor_util:replace_at(
                        maps:get(lines, S),
                        CursorLine,
                        <<CurrentLine/binary, NextLine/binary>>
                    ),
                    S#{lines := delete_at(Lines0, CursorLine + 1)};
                false ->
                    S
            end;
        _ ->
            OldCursorCol = CursorCol,
            S1 = move_word_forwards(S),
            DeleteTo = maps:get(cursor_col, S1),
            S2 = pi_editor_util:set_cursor_col(S1, OldCursorCol),
            Lines = pi_editor_util:replace_at(
                maps:get(lines, S2),
                CursorLine,
                <<
                    (binary_part(CurrentLine, 0, OldCursorCol))/binary,
                    (binary_part(
                        CurrentLine, DeleteTo, byte_size(CurrentLine) - DeleteTo
                    ))/binary
                >>
            ),
            S2#{lines := Lines}
    end.

move_word_backwards(S) ->
    CursorLine = maps:get(cursor_line, S),
    CursorCol = maps:get(cursor_col, S),
    CurrentLine = pi_editor_util:get_line(S, CursorLine),
    case true of
        _ when CursorCol =:= 0 ->
            case CursorLine > 0 of
                true ->
                    S1 = S#{cursor_line := CursorLine - 1},
                    pi_editor_util:set_cursor_col(
                        S1,
                        byte_size(pi_editor_util:get_line(S1, CursorLine - 1))
                    );
                false ->
                    S
            end;
        _ ->
            pi_editor_util:set_cursor_col(
                S, pi_word_navigation:find_word_backward(CurrentLine, CursorCol)
            )
    end.

move_word_forwards(S) ->
    CursorLine = maps:get(cursor_line, S),
    CursorCol = maps:get(cursor_col, S),
    CurrentLine = pi_editor_util:get_line(S, CursorLine),
    case true of
        _ when CursorCol >= byte_size(CurrentLine) ->
            case CursorLine < length(maps:get(lines, S)) - 1 of
                true ->
                    pi_editor_util:set_cursor_col(
                        S#{cursor_line := CursorLine + 1}, 0
                    );
                false ->
                    S
            end;
        _ ->
            pi_editor_util:set_cursor_col(
                S, pi_word_navigation:find_word_forward(CurrentLine, CursorCol)
            )
    end.

insert_text_at_cursor_state(S, Text) ->
    case byte_size(Text) > 0 of
        false ->
            S;
        true ->
            Normalized = pi_editor_util:normalize_text(Text),
            InsertedLines = binary:split(Normalized, <<"\n">>, [global]),
            CursorLine = maps:get(cursor_line, S),
            CursorCol = maps:get(cursor_col, S),
            CurrentLine = pi_editor_util:get_line(S, CursorLine),
            BeforeCursor = binary_part(CurrentLine, 0, CursorCol),
            AfterCursor = binary_part(
                CurrentLine, CursorCol, byte_size(CurrentLine) - CursorCol
            ),
            S1 =
                case InsertedLines of
                    [_] ->
                        Lines = pi_editor_util:replace_at(
                            maps:get(lines, S),
                            CursorLine,
                            <<BeforeCursor/binary, Normalized/binary,
                                AfterCursor/binary>>
                        ),
                        pi_editor_util:set_cursor_col(
                            S#{lines := Lines},
                            CursorCol + byte_size(Normalized)
                        );
                    _ ->
                        FirstInserted = hd(InsertedLines),
                        LastInserted = lists:last(InsertedLines),
                        Middle = lists:sublist(
                            lists:nthtail(1, InsertedLines),
                            length(InsertedLines) - 2
                        ),
                        Lines =
                            lists:sublist(maps:get(lines, S), CursorLine) ++
                                [<<BeforeCursor/binary, FirstInserted/binary>>] ++
                                Middle ++
                                [<<LastInserted/binary, AfterCursor/binary>>] ++
                                lists:nthtail(
                                    CursorLine + 1, maps:get(lines, S)
                                ),
                        S0 = S#{
                            lines := Lines,
                            cursor_line := CursorLine +
                                (length(InsertedLines) - 1)
                        },
                        pi_editor_util:set_cursor_col(
                            S0, byte_size(LastInserted)
                        )
                end,
            notify_change(S1)
    end.

join([], _Sep) ->
    <<>>;
join([H | T], Sep) ->
    lists:foldl(fun(X, Acc) -> <<Acc/binary, Sep/binary, X/binary>> end, H, T).

insert_at(List, Index, Value) ->
    {Before, After} = lists:split(Index, List),
    Before ++ [Value | After].

delete_at(List, Index) ->
    {Before, [_Old | After]} = lists:split(Index, List),
    Before ++ After.

fetch(Key, Opts) ->
    case lists:keyfind(Key, 1, Opts) of
        {Key, Value} -> Value;
        false -> erlang:error({missing_option, Key})
    end.

opt(Key, Opts, Default) ->
    case lists:keyfind(Key, 1, Opts) of
        {Key, Value} -> Value;
        false -> Default
    end.

render(State, Width, Env) ->
    pi_editor_render:render(State, Width, Env).
