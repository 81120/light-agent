-module(pi_input).

-export([
    init/1,
    new/1, new/2,
    get_value/1,
    set_value/2,
    set_on_submit/2,
    set_on_escape/2,
    set_focused/2,
    handle_input/3,
    render/3
]).

-spec init([{atom(), term()}]) -> map().
-spec new(pi_tui:tui()) -> pi_component:component().
-spec new(pi_tui:tui(), [{atom(), term()}]) -> pi_component:component().
-spec get_value(pi_component:component()) -> binary().
-spec set_value(pi_component:component(), binary()) -> ok.
-spec set_on_submit(pi_component:component(), fun((binary()) -> any()) | nil) ->
    ok.
-spec set_on_escape(pi_component:component(), fun(() -> any()) | nil) -> ok.
-spec set_focused(map(), boolean()) -> map().
-spec handle_input(map(), binary(), pi_env:env() | nil) -> map().
-spec render(map(), integer(), pi_env:env()) -> {[binary()], map()}.

-define(PASTE_START, <<"\e[200~">>).
-define(PASTE_END, <<"\e[201~">>).

init(Opts) ->
    #{
        value => <<>>,
        cursor => 0,
        prompt => opt(prompt, Opts, <<"> ">>),
        placeholder => opt(placeholder, Opts, <<>>),
        placeholder_style =>
            case opt(placeholder_style, Opts, nil) of
                nil -> fun(S) -> S end;
                F -> F
            end,
        focused => false,
        on_submit => nil,
        on_escape => nil,
        paste_buffer => <<>>,
        is_in_paste => false
    }.

new(Tui) ->
    new(Tui, []).

new(Tui, Opts) ->
    pi_tui:register(Tui, ?MODULE, Opts).

get_value(Component) ->
    maps:get(value, pi_component:state(Component)).

set_value(Component, NewValue) ->
    pi_component:update(
        Component,
        fun(State) ->
            State#{
                value := NewValue,
                cursor := min(maps:get(cursor, State), byte_size(NewValue))
            }
        end
    ).

set_on_submit(Component, F) ->
    pi_component:update(Component, fun(S) -> S#{on_submit := F} end).

set_on_escape(Component, F) ->
    pi_component:update(Component, fun(S) -> S#{on_escape := F} end).

set_focused(State, Focused) ->
    State#{focused := Focused}.

handle_input(State, Data, _Env) ->
    {State1, Data1} =
        case pi_markdown_render:find_sub(Data, ?PASTE_START, 0) of
            nil ->
                {State, Data};
            _ ->
                {
                    State#{is_in_paste := true, paste_buffer := <<>>},
                    binary:replace(Data, ?PASTE_START, <<>>, [global])
                }
        end,
    case maps:get(is_in_paste, State1) of
        true -> handle_paste_input(State1, Data1);
        false -> handle_key(State1, Data1)
    end.

handle_paste_input(State, Data) ->
    PasteBuffer = <<(maps:get(paste_buffer, State))/binary, Data/binary>>,
    case pi_markdown_render:find_sub(PasteBuffer, ?PASTE_END, 0) of
        nil ->
            State#{paste_buffer := PasteBuffer};
        EndIndex ->
            PasteContent = binary_part(PasteBuffer, 0, EndIndex),
            State1 = handle_paste(State, PasteContent),
            Remaining =
                binary_part(
                    PasteBuffer,
                    EndIndex + byte_size(?PASTE_END),
                    byte_size(PasteBuffer) - EndIndex - byte_size(?PASTE_END)
                ),
            State2 = State1#{is_in_paste := false, paste_buffer := <<>>},
            case byte_size(Remaining) > 0 of
                true -> handle_input(State2, Remaining, nil);
                false -> State2
            end
    end.

handle_key(State, <<"\n">>) ->
    submit(State);
handle_key(State, Data) ->
    case find_action(Data) of
        {ok, Action} ->
            Action(State);
        none ->
            case has_control_chars(Data) of
                true -> State;
                false -> insert_character(State, Data)
            end
    end.

find_action(Data) ->
    Actions =
        [
            {<<"tui.select.cancel">>, fun cancel/1},
            {<<"tui.input.submit">>, fun submit/1},
            {<<"tui.editor.deleteCharBackward">>, fun handle_backspace/1},
            {<<"tui.editor.deleteCharForward">>, fun handle_forward_delete/1},
            {<<"tui.editor.deleteWordBackward">>, fun delete_word_backwards/1},
            {<<"tui.editor.deleteWordForward">>, fun delete_word_forward/1},
            {<<"tui.editor.deleteToLineStart">>, fun delete_to_line_start/1},
            {<<"tui.editor.deleteToLineEnd">>, fun delete_to_line_end/1},
            {<<"tui.editor.cursorLeft">>, fun cursor_left/1},
            {<<"tui.editor.cursorRight">>, fun cursor_right/1},
            {<<"tui.editor.cursorLineStart">>, fun cursor_line_start/1},
            {<<"tui.editor.cursorLineEnd">>, fun cursor_line_end/1},
            {<<"tui.editor.cursorWordLeft">>, fun cursor_word_left/1},
            {<<"tui.editor.cursorWordRight">>, fun cursor_word_right/1}
        ],
    find_action(Data, Actions).

find_action(_Data, []) ->
    none;
find_action(Data, [{Binding, Fun} | Rest]) ->
    case pi_keybindings:matches(Data, Binding) of
        true -> {ok, Fun};
        false -> find_action(Data, Rest)
    end.

cancel(State) ->
    case maps:get(on_escape, State) of
        F when is_function(F) -> F();
        _ -> ok
    end,
    State.

submit(State) ->
    case maps:get(on_submit, State) of
        F when is_function(F) -> F(maps:get(value, State));
        _ -> ok
    end,
    State.

has_control_chars(Data) ->
    lists:any(
        fun(Ch) ->
            case pi_utils:decode_uchars(Ch) of
                [U | _] ->
                    U < 32 orelse U =:= 127 orelse (U >= 128 andalso U =< 159);
                [] ->
                    false
            end
        end,
        pi_utils:graphemes(Data)
    ).

insert_character(State, Char) ->
    Value = maps:get(value, State),
    Cursor = maps:get(cursor, State),
    NewValue =
        <<
            (binary_part(Value, 0, Cursor))/binary,
            Char/binary,
            (binary_part(Value, Cursor, byte_size(Value) - Cursor))/binary
        >>,
    State#{value := NewValue, cursor := Cursor + byte_size(Char)}.

handle_backspace(State) ->
    Value = maps:get(value, State),
    Cursor = maps:get(cursor, State),
    case Cursor > 0 of
        false ->
            State;
        true ->
            BeforeCursor = binary_part(Value, 0, Cursor),
            GraphemeLength =
                case lists:reverse(pi_utils:graphemes(BeforeCursor)) of
                    [Last | _] -> byte_size(Last);
                    [] -> 1
                end,
            NewValue =
                <<
                    (binary_part(Value, 0, Cursor - GraphemeLength))/binary,
                    (binary_part(Value, Cursor, byte_size(Value) - Cursor))/binary
                >>,
            State#{value := NewValue, cursor := Cursor - GraphemeLength}
    end.

handle_forward_delete(State) ->
    Value = maps:get(value, State),
    Cursor = maps:get(cursor, State),
    case Cursor < byte_size(Value) of
        false ->
            State;
        true ->
            AfterCursor = binary_part(Value, Cursor, byte_size(Value) - Cursor),
            GraphemeLength =
                case pi_utils:graphemes(AfterCursor) of
                    [First | _] -> byte_size(First);
                    [] -> 1
                end,
            NewValue =
                <<
                    (binary_part(Value, 0, Cursor))/binary,
                    (binary_part(
                        Value,
                        Cursor + GraphemeLength,
                        byte_size(Value) - Cursor - GraphemeLength
                    ))/binary
                >>,
            State#{value := NewValue}
    end.

delete_to_line_start(State) ->
    Value = maps:get(value, State),
    Cursor = maps:get(cursor, State),
    case Cursor > 0 of
        false ->
            State;
        true ->
            State#{
                value := binary_part(Value, Cursor, byte_size(Value) - Cursor),
                cursor := 0
            }
    end.

delete_to_line_end(State) ->
    Value = maps:get(value, State),
    Cursor = maps:get(cursor, State),
    case Cursor < byte_size(Value) of
        false -> State;
        true -> State#{value := binary_part(Value, 0, Cursor)}
    end.

delete_word_backwards(State) ->
    Value = maps:get(value, State),
    Cursor = maps:get(cursor, State),
    case Cursor > 0 of
        false ->
            State;
        true ->
            DeleteFrom = pi_word_navigation:find_word_backward(Value, Cursor),
            NewValue =
                <<
                    (binary_part(Value, 0, DeleteFrom))/binary,
                    (binary_part(Value, Cursor, byte_size(Value) - Cursor))/binary
                >>,
            State#{value := NewValue, cursor := DeleteFrom}
    end.

delete_word_forward(State) ->
    Value = maps:get(value, State),
    Cursor = maps:get(cursor, State),
    case Cursor < byte_size(Value) of
        false ->
            State;
        true ->
            DeleteTo = pi_word_navigation:find_word_forward(Value, Cursor),
            NewValue =
                <<
                    (binary_part(Value, 0, Cursor))/binary,
                    (binary_part(Value, DeleteTo, byte_size(Value) - DeleteTo))/binary
                >>,
            State#{value := NewValue}
    end.

cursor_left(State) ->
    Value = maps:get(value, State),
    Cursor = maps:get(cursor, State),
    case Cursor > 0 of
        false ->
            State;
        true ->
            BeforeCursor = binary_part(Value, 0, Cursor),
            case lists:reverse(pi_utils:graphemes(BeforeCursor)) of
                [LastGrapheme | _] ->
                    State#{cursor := Cursor - byte_size(LastGrapheme)};
                [] ->
                    State#{cursor := Cursor - 1}
            end
    end.

cursor_right(State) ->
    Value = maps:get(value, State),
    Cursor = maps:get(cursor, State),
    case Cursor < byte_size(Value) of
        false ->
            State;
        true ->
            AfterCursor = binary_part(Value, Cursor, byte_size(Value) - Cursor),
            case pi_utils:graphemes(AfterCursor) of
                [FirstGrapheme | _] ->
                    State#{cursor := Cursor + byte_size(FirstGrapheme)};
                [] ->
                    State#{cursor := Cursor + 1}
            end
    end.

cursor_line_start(State) ->
    State#{cursor := 0}.

cursor_line_end(State) ->
    State#{cursor := byte_size(maps:get(value, State))}.

cursor_word_left(State) ->
    Value = maps:get(value, State),
    Cursor = maps:get(cursor, State),
    case Cursor > 0 of
        true ->
            State#{
                cursor := pi_word_navigation:find_word_backward(Value, Cursor)
            };
        false ->
            State
    end.

cursor_word_right(State) ->
    Value = maps:get(value, State),
    Cursor = maps:get(cursor, State),
    case Cursor < byte_size(Value) of
        true ->
            State#{
                cursor := pi_word_navigation:find_word_forward(Value, Cursor)
            };
        false ->
            State
    end.

handle_paste(State, PastedText) ->
    T1 = binary:replace(PastedText, <<"\r">>, <<"    ">>, [global]),
    T2 = binary:replace(T1, <<"\n">>, <<"    ">>, [global]),
    CleanText = binary:replace(T2, <<"\t">>, <<"    ">>, [global]),
    Value = maps:get(value, State),
    Cursor = maps:get(cursor, State),
    NewValue =
        <<
            (binary_part(Value, 0, Cursor))/binary,
            CleanText/binary,
            (binary_part(Value, Cursor, byte_size(Value) - Cursor))/binary
        >>,
    State#{value := NewValue, cursor := Cursor + byte_size(CleanText)}.

render(State, Width, _Env) ->
    Prompt = maps:get(prompt, State),
    AvailableWidth = Width - pi_utils:visible_width(Prompt),
    case true of
        _ when AvailableWidth =< 0 ->
            {
                [
                    pi_truncate:truncate_to_width(Prompt, Width, [
                        {ellipsis, <<>>}
                    ])
                ],
                State
            };
        _ ->
            Value = maps:get(value, State),
            Placeholder = maps:get(placeholder, State),
            case true of
                _ when Value =:= <<>> andalso Placeholder =/= <<>> ->
                    render_placeholder(
                        State, AvailableWidth, Prompt, Placeholder
                    );
                _ ->
                    render_value(State, AvailableWidth, Prompt)
            end
    end.

render_placeholder(State, AvailableWidth, Prompt, Placeholder) ->
    PlaceholderText =
        pi_truncate:truncate_to_width(Placeholder, AvailableWidth, [
            {ellipsis, <<>>}
        ]),
    case pi_utils:graphemes(PlaceholderText) of
        [] ->
            {[Prompt], State};
        [AtCursor | _] ->
            AfterCursor =
                binary_part(
                    PlaceholderText,
                    byte_size(AtCursor),
                    byte_size(PlaceholderText) - byte_size(AtCursor)
                ),
            Marker =
                case maps:get(focused, State) of
                    true -> pi_tui:cursor_marker();
                    false -> <<>>
                end,
            Style = maps:get(placeholder_style, State),
            CursorChar = pi_tui:render_fake_cursor(Style(AtCursor)),
            TextWithCursor =
                <<Marker/binary, CursorChar/binary,
                    (Style(AfterCursor))/binary>>,
            Padding =
                binary:copy(
                    <<" ">>,
                    max(
                        0,
                        AvailableWidth - pi_utils:visible_width(TextWithCursor)
                    )
                ),
            {[<<Prompt/binary, TextWithCursor/binary, Padding/binary>>], State}
    end.

render_value(State, AvailableWidth, Prompt) ->
    Value = maps:get(value, State),
    Cursor = maps:get(cursor, State),
    TotalWidth = pi_utils:visible_width(Value),
    {VisibleText, CursorDisplay} =
        case TotalWidth < AvailableWidth of
            true ->
                {Value, Cursor};
            false ->
                ScrollWidth =
                    case Cursor =:= byte_size(Value) of
                        true -> AvailableWidth - 1;
                        false -> AvailableWidth
                    end,
                CursorCol = pi_utils:visible_width(
                    binary_part(Value, 0, Cursor)
                ),
                case ScrollWidth > 0 of
                    false ->
                        {<<>>, 0};
                    true ->
                        HalfWidth = ScrollWidth div 2,
                        StartCol =
                            case true of
                                _ when CursorCol < HalfWidth ->
                                    0;
                                _ when CursorCol > TotalWidth - HalfWidth ->
                                    max(0, TotalWidth - ScrollWidth);
                                _ ->
                                    max(0, CursorCol - HalfWidth)
                            end,
                        Visible = pi_utils:slice_by_column(
                            Value, StartCol, ScrollWidth, true
                        ),
                        BeforeCursor =
                            pi_utils:slice_by_column(
                                Value,
                                StartCol,
                                max(0, CursorCol - StartCol),
                                true
                            ),
                        {Visible, byte_size(BeforeCursor)}
                end
        end,
    Rest =
        binary_part(
            VisibleText,
            min(CursorDisplay, byte_size(VisibleText)),
            max(0, byte_size(VisibleText) - CursorDisplay)
        ),
    {AtCursor, AfterCursor} =
        case pi_utils:graphemes(Rest) of
            [First | _] ->
                {First,
                    binary_part(
                        Rest,
                        byte_size(First),
                        byte_size(Rest) - byte_size(First)
                    )};
            [] ->
                {<<" ">>, <<>>}
        end,
    BeforeCursor2 = binary_part(
        VisibleText, 0, min(CursorDisplay, byte_size(VisibleText))
    ),
    Marker =
        case maps:get(focused, State) of
            true -> pi_tui:cursor_marker();
            false -> <<>>
        end,
    CursorChar = pi_tui:render_fake_cursor(AtCursor),
    TextWithCursor =
        <<BeforeCursor2/binary, Marker/binary, CursorChar/binary,
            AfterCursor/binary>>,
    VisualLength = pi_utils:visible_width(TextWithCursor),
    Padding = binary:copy(<<" ">>, max(0, AvailableWidth - VisualLength)),
    {[<<Prompt/binary, TextWithCursor/binary, Padding/binary>>], State}.

opt(Key, Opts, Default) ->
    case lists:keyfind(Key, 1, Opts) of
        {Key, Value} -> Value;
        false -> Default
    end.
