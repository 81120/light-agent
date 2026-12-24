-module(baymax_transcript).

-export([
    new/2, new/3,
    container/1,
    scroll_to_end/1,
    show_help/1,
    reset/1,
    add_user_message/2,
    add_error/2,
    add_aborted/1,
    reset_streaming/1,
    handle_event/2
]).

-export_type([event/0]).

-type delta_event() ::
    {assistant_start, term()}
    | {assistant_done, term(), term()}
    | {assistant_error, term(), term()}
    | {text_start, term(), term()}
    | {text_delta, term(), binary(), term()}
    | {text_end, term(), term(), term()}
    | {thinking_start, term(), term()}
    | {thinking_delta, term(), binary(), term()}
    | {thinking_end, term(), term(), term()}
    | {toolcall_start, term(), term()}
    | {toolcall_delta, term(), term(), term()}
    | {toolcall_end, term(), term(), term()}.
-type event() ::
    agent_start
    | turn_start
    | {turn_end, pi_message:message(), [pi_message:message()]}
    | {agent_end, [pi_message:message()]}
    | {message_start, pi_message:message()}
    | {message_update, pi_message:message(), delta_event()}
    | {message_end, pi_message:message()}
    | {tool_execution_start, binary(), binary(), map()}
    | {tool_execution_end, binary(), binary(), term(), boolean(),
        non_neg_integer() | nil}.

-spec new(pi_tui:tui(), pi_component:component()) -> map().
-spec new(
    pi_tui:tui(),
    pi_component:component(),
    fun((binary()) -> binary()) | nil
) -> map().
-spec container(map()) -> pi_component:component().
-spec scroll_to_end(map()) -> ok.
-spec show_help(map()) -> map().
-spec reset(map()) -> map().
-spec add_user_message(map(), binary()) -> map().
-spec add_error(map(), binary()) -> map().
-spec add_aborted(map()) -> map().
-spec reset_streaming(map()) -> map().
-spec handle_event(map(), event()) -> map().

new(Tui, ScrollState) ->
    new(Tui, ScrollState, nil).

new(Tui, ScrollState, BgFn) ->
    Container = pi_box:new(Tui, [{padding_x, 2}, {padding_y, 1}, {bg_fn, BgFn}]),
    T = #{
        container => Container,
        scroll_state => ScrollState,
        tui => Tui,
        current => nil,
        thought_buf => nil,
        thought_line => nil,
        thought_body => nil,
        thought_start => 0.0,
        tool_components => #{}
    },
    add_welcome(T).

container(#{container := Container}) ->
    Container.

scroll_to_end(#{scroll_state := ScrollState, tui := Tui}) ->
    pi_scroll_view:scroll_to_end(ScrollState),
    pi_tui:request_render(Tui).

show_help(#{container := Container, tui := Tui} = T) ->
    pi_box:add_child(Container, pi_spacer:new(Tui, [{lines, 1}])),
    add_markdown(T, help_text()),
    scroll_to_end(T),
    T.

reset(#{container := Container} = T) ->
    pi_box:clear(Container),
    T1 = reset_streaming(T),
    T2 = add_welcome(T1),
    scroll_to_end(T2),
    T2.

add_user_message(#{container := Container, tui := Tui} = T, Prompt) ->
    Line =
        pi_text:new(
            Tui,
            [
                {text_value, <<
                    (baymax_fmt:blue(<<"› "/utf8>>))/binary, Prompt/binary
                >>},
                {padding_x, 0},
                {padding_y, 0}
            ]
        ),
    Panel =
        pi_message_panel:new(
            Tui,
            [
                {child, Line},
                {rail_color, pi_theme:blue_color()},
                {gap_style, pi_theme:panel_alt_style()}
            ]
        ),
    pi_box:add_child(Container, Panel),
    scroll_to_end(T),
    T.

add_error(#{container := Container, tui := Tui} = T, Message) ->
    Line = pi_text:new(Tui, [
        {text_value, Message}, {padding_x, 0}, {padding_y, 0}
    ]),
    Panel =
        pi_message_panel:new(
            Tui,
            [
                {child, Line},
                {rail_color, pi_theme:red_color()},
                {gap_style, pi_theme:panel_alt_style()}
            ]
        ),
    pi_box:add_child(Container, Panel),
    T.

add_aborted(T) ->
    add_error(T, baymax_fmt:red(<<"⚠ aborted"/utf8>>)).

reset_streaming(T) ->
    T#{
        current := nil,
        thought_buf := nil,
        thought_line := nil,
        thought_body := nil
    }.

handle_event(
    T, {message_update, _Message, {text_delta, _Index, Delta, _Partial}}
) ->
    {T1, Buf0, Md} = ensure_text_component(T),
    Buf = <<Buf0/binary, Delta/binary>>,
    pi_markdown:set_text(Md, Buf),
    pi_tui:request_render(maps:get(tui, T1)),
    T1#{current := #{buf => Buf, md => Md}};
handle_event(
    #{thought_line := ThoughtLine} = T,
    {message_update, _Message, {thinking_start, _Index, _Partial}}
) ->
    case ThoughtLine of
        nil ->
            Tui = maps:get(tui, T),
            Container = maps:get(container, T),
            Line = pi_text:new(Tui, [{padding_x, 0}, {padding_y, 0}]),
            pi_text:set_text(
                Line,
                <<
                    (baymax_fmt:yellow(<<"✻"/utf8>>))/binary,
                    (baymax_fmt:dim(<<" Thinking…"/utf8>>))/binary
                >>
            ),
            Body = pi_text:new(Tui, [{padding_x, 0}, {padding_y, 0}]),
            pi_box:add_child(Container, Line),
            pi_box:add_child(Container, Body),
            pi_box:add_child(Container, pi_spacer:new(Tui, [{lines, 1}])),
            pi_tui:request_render(Tui),
            T#{
                thought_buf := <<>>,
                thought_line := Line,
                thought_body := Body,
                thought_start := pi_message:now()
            };
        _ ->
            T
    end;
handle_event(
    #{thought_buf := nil} = T,
    {message_update, _Message, {thinking_delta, _Index, _Delta, _Partial}}
) ->
    T;
handle_event(
    #{thought_body := nil} = T,
    {message_update, _Message, {thinking_delta, _Index, _Delta, _Partial}}
) ->
    T;
handle_event(
    T, {message_update, _Message, {thinking_delta, _Index, Delta, _Partial}}
) ->
    Buf = <<(maps:get(thought_buf, T))/binary, Delta/binary>>,
    pi_text:set_text(maps:get(thought_body, T), baymax_fmt:dim(Buf)),
    pi_tui:request_render(maps:get(tui, T)),
    T#{thought_buf := Buf};
handle_event(
    #{thought_line := nil} = T,
    {message_update, _Message, {thinking_end, _Index, _Content, _Partial}}
) ->
    T;
handle_event(
    T, {message_update, _Message, {thinking_end, _Index, _Content, _Partial}}
) ->
    Duration = pi_message:now() - maps:get(thought_start, T),
    pi_text:set_text(
        maps:get(thought_line, T),
        <<
            (baymax_fmt:yellow(<<"✻"/utf8>>))/binary,
            (baymax_fmt:dim(
                <<" Thought (",
                    (baymax_fmt:format_short_duration(Duration))/binary, ")">>
            ))/binary
        >>
    ),
    pi_tui:request_render(maps:get(tui, T)),
    reset_streaming(T);
handle_event(T, {tool_execution_start, ToolCallId, ToolName, _Args}) ->
    T1 = T#{current := nil},
    Tui = maps:get(tui, T1),
    Container = maps:get(container, T1),
    Line = pi_text:new(Tui, [{padding_x, 0}, {padding_y, 0}]),
    pi_text:set_text(
        Line,
        <<
            (baymax_fmt:accent(<<(<<"⏺ "/utf8>>)/binary, ToolName/binary>>))/binary,
            (baymax_fmt:dim(<<" running…"/utf8>>))/binary
        >>
    ),
    pi_box:add_child(Container, Line),
    pi_tui:request_render(Tui),
    T1#{
        tool_components := (maps:get(tool_components, T1))#{ToolCallId => Line}
    };
handle_event(
    T, {tool_execution_end, ToolCallId, ToolName, _Result, IsError, DurationMs}
) ->
    case maps:get(ToolCallId, maps:get(tool_components, T), nil) of
        nil ->
            T;
        Line ->
            MsText =
                case is_integer(DurationMs) of
                    true ->
                        <<" (", (integer_to_binary(DurationMs))/binary, "ms)">>;
                    false ->
                        <<>>
                end,
            Marker =
                case IsError of
                    true ->
                        baymax_fmt:red(
                            <<(<<"✗ "/utf8>>)/binary, ToolName/binary>>
                        );
                    false ->
                        baymax_fmt:green(
                            <<(<<"✓ "/utf8>>)/binary, ToolName/binary>>
                        )
                end,
            pi_text:set_text(
                Line, <<Marker/binary, (baymax_fmt:dim(MsText))/binary>>
            ),
            pi_tui:request_render(maps:get(tui, T)),
            T#{
                tool_components := maps:remove(
                    ToolCallId, maps:get(tool_components, T)
                )
            }
    end;
handle_event(T, {message_end, #{type := assistant} = Message}) ->
    case maps:get(stop_reason, Message) of
        Reason when Reason =:= error; Reason =:= aborted ->
            Label =
                case maps:get(stop_reason, Message) of
                    aborted -> <<"aborted">>;
                    error -> <<"error">>
                end,
            Text =
                case maps:get(error_message, Message) of
                    nil ->
                        <<(<<"⚠ "/utf8>>)/binary, Label/binary>>;
                    ErrorMessage when is_binary(ErrorMessage) ->
                        <<(<<"⚠ "/utf8>>)/binary, ErrorMessage/binary>>
                end,
            Red = baymax_fmt:red(Text),
            T1 =
                case maps:get(current, T) of
                    #{md := Md} ->
                        pi_markdown:set_text(Md, Red),
                        T;
                    nil ->
                        add_error(T, Red)
                end,
            T2 = reset_streaming(T1),
            pi_tui:request_render(maps:get(tui, T2)),
            T2;
        _Other ->
            reset_streaming(T)
    end;
handle_event(T, _Event) ->
    T.

add_welcome(#{container := Container, tui := Tui} = T) ->
    add_markdown(T, welcome_text()),
    pi_box:add_child(Container, pi_spacer:new(Tui, [{lines, 1}])),
    T.

add_markdown(#{container := Container, tui := Tui}, Text) ->
    Md = pi_markdown:new(Tui, [{text_value, Text}]),
    pi_box:add_child(Container, Md).

ensure_text_component(#{current := #{buf := Buf, md := Md}} = T) ->
    {T, Buf, Md};
ensure_text_component(#{tui := Tui, container := Container} = T) ->
    Md = pi_markdown:new(Tui, []),
    Panel =
        pi_message_panel:new(
            Tui,
            [
                {child, Md},
                {rail_color, pi_theme:accent_color()},
                {gap_style, pi_theme:panel_alt_style()}
            ]
        ),
    pi_box:add_child(Container, Panel),
    {T#{current := #{buf => <<>>, md => Md}}, <<>>, Md}.

welcome_text() ->
    join(
        [
            <<"Hi, I am **Baymax**, your personal agent.">>,
            <<>>,
            <<"Ask me anything; I can read/write files and run shell commands.">>,
            <<>>,
            <<"`Ctrl+P` command palette  ·  `Ctrl+C` exit"/utf8>>
        ],
        <<"\n">>
    ).

help_text() ->
    join(
        [
            <<"**Baymax help**">>,
            <<>>,
            <<"- `Enter` sends; `Ctrl+J` inserts a newline">>,
            <<"- `Ctrl+P` opens the command palette">>,
            <<"- `/clear` resets the conversation">>,
            <<"- `Esc` stops the agent while it is working">>,
            <<"- `/quit` exits">>,
            <<"- Mouse wheel / `PageUp` / `PageDown` scroll; `Ctrl+Home` / `Ctrl+End` jump">>,
            <<"- `Ctrl+C` exits">>
        ],
        <<"\n">>
    ).

join([H | T], Sep) ->
    lists:foldl(fun(X, Acc) -> <<Acc/binary, Sep/binary, X/binary>> end, H, T).
