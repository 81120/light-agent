-module(baymax_app).

-export([version/0, escape_stops_agent/3, run/0]).

-spec version() -> binary().
-spec escape_stops_agent(boolean(), boolean(), binary()) -> boolean().
-spec run() -> ok.

-define(VERSION, <<"0.1.0">>).

version() ->
    ?VERSION.

escape_stops_agent(Responding, PaletteOpen, Data) ->
    Responding andalso (not PaletteOpen) andalso
        pi_keys:matches_key(Data, <<"escape">>).

run() ->
    {Model, StreamFn} = baymax_config:make_provider(),
    {ok, Agent} =
        pi_agent:start_link(
            [
                {system_prompt,
                    <<"You are Baymax, the user's smart personal agent running in a terminal. ",
                        "You help with questions, planning, files, and shell tasks using your ",
                        "tools. Keep answers concise and use markdown. When asked who you are, ",
                        "say you are Baymax.">>},
                {model, Model},
                {stream_fn, StreamFn},
                {tools, build_tools()}
            ]
        ),
    App = self(),
    {ok, Terminal} = pi_terminal:start_link(),
    {ok, Tui} = pi_tui_alt_screen:start_link(Terminal),
    Flags =
        pi_tui:register(
            Tui,
            baymax_flags,
            [{session_start, pi_message:now()}]
        ),
    LeftBg =
        fun(Line) ->
            pi_theme:paint_line(
                pi_theme:panel_alt_style(),
                pi_utils:visible_width(Line),
                Line
            )
        end,
    ScrollState = pi_scroll_view:new(Tui),
    Transcript = baymax_transcript:new(Tui, ScrollState, LeftBg),
    TranscriptBox = baymax_transcript:container(Transcript),
    Loader =
        pi_loader:new(
            Tui,
            fun baymax_fmt:accent/1,
            fun baymax_fmt:dim/1,
            [{message, <<"Thinking...">>}]
        ),
    LoaderBox =
        pi_box:new(Tui, [{padding_x, 1}, {padding_y, 0}, {bg_fn, LeftBg}]),
    pi_box:add_child(LoaderBox, Loader),
    EditorTheme =
        #{border_color => fun baymax_fmt:accent/1},
    Editor =
        pi_editor:new(
            Tui,
            EditorTheme,
            [{show_borders, false}, {placeholder, <<"Type a message...">>}]
        ),
    Composer =
        pi_composer:new(
            Tui,
            [
                {child, Editor},
                {padding_x, 2},
                {padding_right, 2},
                {padding_y, 1},
                {footer_gap, 1},
                {footer_left, fun(_Env) ->
                    <<
                        (baymax_fmt:accent(<<"BUILD">>))/binary,
                        (baymax_fmt:dim(<<" · enter send"/utf8>>))/binary
                    >>
                end},
                {footer_right, fun(_Env) ->
                    baymax_fmt:dim(maps:get(model_id, Model))
                end}
            ]
        ),
    Workspace = baymax_fmt:abbreviate_home(cwd()),
    ToolNames = [maps:get(name, Tool) || Tool <- pi_agent:tools(Agent)],
    Sidebar =
        pi_sidebar:new(
            Tui,
            fun(Env) ->
                sidebar_data(Env, Flags, Agent, Model, ToolNames, Workspace)
            end
        ),
    PaletteFilter = pi_input:new(Tui),
    PaletteTheme =
        #{
            selected_prefix => fun baymax_fmt:accent/1,
            selected_text => fun baymax_fmt:accent/1,
            description => fun baymax_fmt:dim/1,
            scroll_info => fun baymax_fmt:dim/1,
            no_match => fun baymax_fmt:dim/1
        },
    PaletteItems =
        [
            #{
                value => <<"/help">>,
                label => <<"/help">>,
                description => <<"show keyboard and command help">>
            },
            #{
                value => <<"/clear">>,
                label => <<"/clear">>,
                description => <<"clear the conversation">>
            },
            #{
                value => <<"/quit">>,
                label => <<"/quit">>,
                description => <<"quit baymax">>
            }
        ],
    PaletteList = pi_select_list:new(Tui, PaletteItems, 5, PaletteTheme),
    Palette = baymax_palette_view:new(Tui, PaletteFilter, PaletteList),
    PaletteBox = pi_box:new(Tui, [
        {padding_x, 0}, {padding_y, 0}, {bg_fn, LeftBg}
    ]),
    pi_box:add_child(PaletteBox, Palette),
    pi_tui_alt_screen:set_default_style(
        Tui,
        pi_theme:default_style()
    ),
    pi_tui_alt_screen:set_layout_tree(
        Tui,
        layout_tree(
            TranscriptBox,
            ScrollState,
            LoaderBox,
            Flags,
            PaletteBox,
            Composer,
            Sidebar
        )
    ),
    pi_editor:set_on_submit(
        Editor,
        fun(Value) -> erlang:send(App, {submit, Value}) end
    ),
    pi_select_list:set_on_select(
        PaletteList,
        fun(Item) -> erlang:send(App, {command, maps:get(value, Item)}) end
    ),
    pi_select_list:set_on_cancel(
        PaletteList,
        fun() -> erlang:send(App, palette_cancel) end
    ),
    _UnsubscribeEvents = pi_agent:subscribe(Agent, App),
    _RemoverKeys =
        pi_tui:add_input_listener(
            Tui,
            fun(Data) -> input_listener(App, Data) end
        ),
    maybe_input_log(Tui),
    pi_tui:set_focus(Tui, Editor),
    pi_tui:start(Tui),
    State =
        #{
            agent => Agent,
            tui => Tui,
            transcript => Transcript,
            loader => Loader,
            editor => Editor,
            flags => Flags,
            palette => Palette,
            turn_start => 0.0,
            muted => false
        },
    schedule_tick(),
    run_loop(State).

layout_tree(
    TranscriptBox, ScrollState, LoaderBox, Flags, PaletteBox, Composer, Sidebar
) ->
    ScrollNode = {scroll, {leaf, TranscriptBox}, ScrollState},
    ScrollOpts = pi_layout:opts([{grow, 1}, {basis, 1}]),
    LoaderNode = {leaf, LoaderBox},
    LoaderOpts =
        pi_layout:opts(
            [
                {visible, fun(Env) ->
                    F = pi_env:component_state(Env, Flags),
                    maps:get(is_responding, F) orelse
                        maps:get(show_thought_record, F)
                end}
            ]
        ),
    PaletteNode = {leaf, PaletteBox},
    PaletteOpts =
        pi_layout:opts(
            [
                {visible, fun(Env) ->
                    maps:get(palette_open, pi_env:component_state(Env, Flags))
                end}
            ]
        ),
    ComposerNode = {leaf, Composer},
    Vstack =
        {vstack, 0, [
            {ScrollNode, ScrollOpts},
            {LoaderNode, LoaderOpts},
            {PaletteNode, PaletteOpts},
            {ComposerNode, pi_layout:default_opts()}
        ]},
    VstackOpts =
        pi_layout:opts(
            [{grow, 1}, {basis, 1}, {bg, pi_theme:panel_alt_style()}]
        ),
    SidebarNode = {leaf, Sidebar},
    SidebarOpts = pi_layout:opts([{basis, 42}, {shrink, 0}]),
    {hstack, 1, [{Vstack, VstackOpts}, {SidebarNode, SidebarOpts}]}.

sidebar_data(Env, Flags, Agent, Model, ToolNames, Workspace) ->
    F = pi_env:component_state(Env, Flags),
    {Tokens, Cost} = usage_stats(Agent),
    #{
        title => maps:get(session_title, F),
        context_tokens => Tokens,
        context_window => maps:get(context_window, Model),
        cost_usd => Cost,
        tools => ToolNames,
        session => baymax_fmt:format_duration(
            pi_message:now() - maps:get(session_start, F)
        ),
        workspace => Workspace,
        version => ?VERSION
    }.

input_listener(App, Data) ->
    case pi_keys:matches_key(Data, <<"ctrl+p">>) of
        true ->
            erlang:send(App, toggle_palette),
            consume;
        false ->
            case pi_keys:matches_key(Data, <<"ctrl+c">>) of
                true ->
                    erlang:send(App, quit),
                    consume;
                false ->
                    case pi_keys:matches_key(Data, <<"escape">>) of
                        true ->
                            erlang:send(App, escape_pressed),
                            continue;
                        false ->
                            continue
                    end
            end
    end.

maybe_input_log(Tui) ->
    case os:getenv("BAYMAX_INPUT_LOG") of
        false ->
            ok;
        Path ->
            _Listener =
                pi_tui:add_input_listener(
                    Tui,
                    fun(Data) ->
                        Line = format_term(Data),
                        _ = file:write_file(Path, <<Line/binary, "\n">>, [
                            append
                        ]),
                        continue
                    end
                ),
            ok
    end.

run_loop(State) ->
    receive
        quit ->
            pi_tui:stop(maps:get(tui, State));
        Message ->
            run_loop(handle_message(State, Message))
    after infinity ->
        ok
    end.

handle_message(State, {submit, Value}) ->
    handle_submit(State, Value);
handle_message(State, {command, Value}) ->
    handle_command(State, Value);
handle_message(State, toggle_palette) ->
    toggle_palette(State);
handle_message(State, palette_cancel) ->
    close_palette(State);
handle_message(State, escape_pressed) ->
    handle_escape(State);
handle_message(State, {agent_event, Event}) ->
    handle_agent_event(State, Event);
handle_message(State, tick) ->
    pi_tui:request_render(maps:get(tui, State)),
    schedule_tick(),
    State;
handle_message(State, _Message) ->
    State.

handle_submit(State, Value) ->
    case maps:get(is_responding, pi_component:state(maps:get(flags, State))) of
        true ->
            State;
        false ->
            Trimmed = string:trim(Value),
            case true of
                _ when Trimmed =:= <<"/clear">> ->
                    clear_conversation(State);
                _ when Trimmed =:= <<"/help">> ->
                    show_help(State);
                _ when Trimmed =:= <<"/quit">> ->
                    erlang:send(self(), quit),
                    State;
                _ when Trimmed =:= <<>> ->
                    State;
                _ ->
                    start_turn(State, Trimmed)
            end
    end.

handle_command(State, Value) ->
    State1 = close_palette(State),
    case Value of
        <<"/help">> ->
            show_help(State1);
        <<"/clear">> ->
            clear_conversation(State1);
        <<"/quit">> ->
            erlang:send(self(), quit),
            State1;
        _ ->
            State1
    end.

show_help(State) ->
    Transcript = baymax_transcript:show_help(maps:get(transcript, State)),
    State#{transcript := Transcript}.

start_turn(State, Prompt) ->
    Flags = maps:get(flags, State),
    Loader = maps:get(loader, State),
    Editor = maps:get(editor, State),
    Tui = maps:get(tui, State),
    set_session_title(Flags, Prompt),
    pi_component:update(
        Flags,
        fun(F) -> F#{is_responding := true, show_thought_record := false} end
    ),
    Transcript0 = baymax_transcript:reset_streaming(
        maps:get(transcript, State)
    ),
    Transcript1 = baymax_transcript:add_user_message(Transcript0, Prompt),
    pi_loader:set_message(Loader, <<"Thinking...">>),
    pi_loader:set_indicator(Loader, nil),
    pi_editor:set_disable_submit(Editor, true),
    pi_agent:prompt(maps:get(agent, State), Prompt),
    pi_tui:request_render(Tui),
    State#{transcript := Transcript1, turn_start := pi_message:now()}.

finish_turn(State, Aborted) ->
    Flags = maps:get(flags, State),
    Loader = maps:get(loader, State),
    Editor = maps:get(editor, State),
    Tui = maps:get(tui, State),
    pi_loader:stop(Loader),
    pi_loader:set_indicator(
        Loader,
        #{
            frames => [],
            interval_ms => 0
        }
    ),
    Duration =
        baymax_fmt:format_short_duration(
            pi_message:now() - maps:get(turn_start, State)
        ),
    Suffix =
        case Aborted of
            true -> baymax_fmt:red(<<" · aborted"/utf8>>);
            false -> <<>>
        end,
    pi_loader:set_message(
        Loader,
        <<
            (baymax_fmt:yellow(<<"✻"/utf8>>))/binary,
            (baymax_fmt:dim(<<" Thought (", Duration/binary, ")">>))/binary,
            Suffix/binary
        >>
    ),
    pi_component:update(
        Flags,
        fun(F) -> F#{show_thought_record := true, is_responding := false} end
    ),
    Transcript = baymax_transcript:reset_streaming(maps:get(transcript, State)),
    pi_editor:set_disable_submit(Editor, false),
    pi_tui:request_render(Tui),
    State#{transcript := Transcript}.

clear_conversation(State) ->
    Flags = maps:get(flags, State),
    Transcript = baymax_transcript:reset(maps:get(transcript, State)),
    pi_agent:reset(maps:get(agent, State)),
    pi_component:update(
        Flags,
        fun(F) ->
            F#{
                session_title := <<"New session">>,
                session_start := pi_message:now(),
                show_thought_record := false
            }
        end
    ),
    State#{transcript := Transcript}.

handle_escape(State) ->
    Flags = maps:get(flags, State),
    F = pi_component:state(Flags),
    case
        escape_stops_agent(
            maps:get(is_responding, F),
            maps:get(palette_open, F),
            <<27>>
        )
    of
        true ->
            pi_agent:abort(maps:get(agent, State)),
            Transcript = baymax_transcript:add_aborted(
                maps:get(transcript, State)
            ),
            State1 = finish_turn(State, true),
            State1#{transcript := Transcript, muted := true};
        false ->
            State
    end.

handle_agent_event(State, agent_start) ->
    State#{muted := false};
handle_agent_event(State, {agent_end, _Result}) ->
    Flags = maps:get(flags, State),
    case maps:get(is_responding, pi_component:state(Flags)) of
        true -> finish_turn(State, false);
        false -> State
    end;
handle_agent_event(State, Event) ->
    case maps:get(muted, State) of
        true ->
            State;
        false ->
            Transcript = baymax_transcript:handle_event(
                maps:get(transcript, State), Event
            ),
            State#{transcript := Transcript}
    end.

toggle_palette(State) ->
    F = pi_component:state(maps:get(flags, State)),
    case maps:get(palette_open, F) of
        true -> close_palette(State);
        false -> open_palette(State, <<>>)
    end.

open_palette(State, Filter) ->
    Flags = maps:get(flags, State),
    Tui = maps:get(tui, State),
    Palette = maps:get(palette, State),
    pi_component:update(Flags, fun(F) -> F#{palette_open := true} end),
    pi_tui_alt_screen:set_scroll_keys_enabled(Tui, false),
    pi_input:set_value(baymax_palette_view:filter(Palette), Filter),
    pi_select_list:set_filter(baymax_palette_view:list(Palette), Filter),
    pi_tui:set_focus(Tui, Palette),
    pi_tui:request_render(Tui),
    State.

close_palette(State) ->
    Flags = maps:get(flags, State),
    Tui = maps:get(tui, State),
    Editor = maps:get(editor, State),
    pi_component:update(Flags, fun(F) -> F#{palette_open := false} end),
    pi_tui_alt_screen:set_scroll_keys_enabled(Tui, true),
    pi_tui:set_focus(Tui, Editor),
    pi_tui:request_render(Tui),
    State.

set_session_title(Flags, Prompt) ->
    F = pi_component:state(Flags),
    case maps:get(session_title, F) of
        <<"New session">> ->
            FirstLine =
                case binary:split(Prompt, <<"\n">>) of
                    [First | _] -> string:trim(First);
                    [] -> <<>>
                end,
            case FirstLine of
                <<>> ->
                    ok;
                _ ->
                    pi_component:update(
                        Flags,
                        fun(State) ->
                            State#{
                                session_title :=
                                    pi_truncate:truncate_to_width(
                                        FirstLine, 80, [
                                            {ellipsis, <<"…"/utf8>>}
                                        ]
                                    )
                            }
                        end
                    )
            end;
        _ ->
            ok
    end.

usage_stats(Agent) ->
    lists:foldl(
        fun(Message, {Tokens, Cost}) ->
            case maps:get(type, Message, undefined) of
                assistant ->
                    Usage = maps:get(usage, Message),
                    Total = maps:get(total_tokens, Usage),
                    Tokens1 =
                        case Total > 0 of
                            true -> Total;
                            false -> Tokens
                        end,
                    {Tokens1, Cost + maps:get(cost_usd, Usage)};
                _ ->
                    {Tokens, Cost}
            end
        end,
        {0, 0.0},
        pi_agent:messages(Agent)
    ).

build_tools() ->
    Tools = pi_builtin_tools:create(),
    case baymax_config:get_config([<<"TAVILY_API_KEY">>]) of
        ApiKey when is_binary(ApiKey), ApiKey =/= <<>> ->
            Tools ++ [baymax_web_search:create(ApiKey)];
        _ ->
            Tools
    end.

schedule_tick() ->
    erlang:send_after(1000, self(), tick).

cwd() ->
    {ok, Dir} = file:get_cwd(),
    list_to_binary(Dir).

format_term(Term) ->
    case unicode:characters_to_binary(io_lib:format("~p", [Term])) of
        Bin when is_binary(Bin) -> Bin;
        Error -> erlang:error({format_failed, Error})
    end.
