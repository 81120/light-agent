-module(pi_tui).

-include("pi_tui.hrl").

-behaviour(gen_server).

-export([
    cursor_marker/0,
    fake_cursor_start/0,
    fake_cursor_end/0,
    segment_reset/0,
    render_fake_cursor/1,
    starts_at/3,
    find_sub/3,
    split_on/2,
    remove_all/2,
    repeat/2,
    strip_osc133_prefix/1,
    resolve_fake_cursors/2,
    extract_cursor_position/2,
    apply_line_resets/1,
    max_render_write_chars/0,
    min_render_interval_ms/0,
    start_link/1, start_link/2,
    register/2, register/3,
    render_component/3,
    handle_input/3,
    state/1,
    terminal/1,
    sleep/2,
    full_redraws/1,
    get_show_hardware_cursor/1,
    set_show_hardware_cursor/2,
    get_clear_on_shrink/1,
    set_clear_on_shrink/2,
    get_focused_component/1,
    set_focus/2,
    set_on_debug/2,
    fork_fiber/2,
    add_input_listener/2,
    before_terminal_start/1,
    after_terminal_start/1,
    before_terminal_stop/1,
    after_terminal_stop/1,
    start/1,
    stop/1,
    request_render/1,
    render_now/1,
    reset_render_state/1,
    invalidate/1,
    make_env/1,
    flush_render_updates/1,
    do_render/1,
    do_stop/1
]).

-export([init/1, handle_call/3, handle_cast/2, handle_info/2]).

-export_type([tui/0, state/0, component/0]).

-type tui() :: pid().
-type state() :: #state{}.
-type component() :: pi_component:component().
-type env() :: pi_env:env().
-type debug_callback() :: fun(() -> any()).
-type input_listener() :: fun(
    (binary()) -> consume | continue | {rewrite, binary()}
).
-type call_request() ::
    {register_component, module(), map()}
    | {component_state, integer()}
    | {render_component, component(), integer()}
    | {component_input, component(), binary()}
    | tui_state
    | {set_show_hardware_cursor, boolean()}
    | {set_clear_on_shrink, boolean()}
    | {set_focus, component() | nil}
    | {set_on_debug, debug_callback() | nil}
    | {module_call, term()}
    | {add_input_listener, input_listener()}
    | tui_start
    | tui_stop
    | render_now
    | reset_render_state.
-type cast_message() ::
    {update_component, integer(), fun((map()) -> map())}
    | {remove_input_listener, reference()}
    | {fork_fiber, fun(() -> any())}.
-type info_message() ::
    {terminal_input, binary()}
    | request_render
    | maybe_render
    | {start_interval, integer(), pos_integer()}
    | {stop_interval, integer()}
    | {interval_tick, integer()}
    | invalidate.

-spec cursor_marker() -> binary().
-spec fake_cursor_start() -> binary().
-spec fake_cursor_end() -> binary().
-spec segment_reset() -> binary().
-spec render_fake_cursor(binary()) -> binary().
-spec starts_at(binary(), non_neg_integer(), binary()) -> boolean().
-spec find_sub(binary(), binary(), integer()) -> non_neg_integer() | nil.
-spec split_on(binary(), binary()) -> [binary()].
-spec remove_all(binary(), binary()) -> binary().
-spec repeat(binary(), integer()) -> binary().
-spec strip_osc133_prefix(binary()) -> binary().
-spec resolve_fake_cursors([binary()], boolean()) -> [binary()].
-spec extract_cursor_position([binary()], non_neg_integer()) ->
    {{non_neg_integer(), non_neg_integer()}, [binary()]} | {nil, [binary()]}.
-spec apply_line_resets([binary()]) -> [binary()].
-spec max_render_write_chars() -> pos_integer().
-spec min_render_interval_ms() -> pos_integer().
-spec start_link(pid()) -> {ok, pid()} | {error, term()} | ignore.
-spec start_link(pid(), [{atom(), term()}]) ->
    {ok, pid()} | {error, term()} | ignore.
-spec register(tui(), module()) -> component().
-spec register(tui(), module(), [{atom(), term()}]) -> component().
-spec render_component(tui(), component(), integer()) -> [binary()].
-spec handle_input(tui(), component(), binary()) -> ok.
-spec state(tui()) -> state().
-spec terminal(tui()) -> pid().
-spec sleep(tui(), number()) -> ok.
-spec full_redraws(tui()) -> non_neg_integer().
-spec get_show_hardware_cursor(tui()) -> boolean().
-spec set_show_hardware_cursor(tui(), boolean()) -> ok.
-spec get_clear_on_shrink(tui()) -> boolean().
-spec set_clear_on_shrink(tui(), boolean()) -> ok.
-spec get_focused_component(tui()) -> component() | nil.
-spec set_focus(tui(), component() | nil) -> ok.
-spec set_on_debug(tui(), debug_callback() | nil) -> ok.
-spec fork_fiber(tui(), fun(() -> any())) -> ok.
-spec add_input_listener(tui(), input_listener()) -> fun(() -> ok).
-spec before_terminal_start(state()) -> state().
-spec after_terminal_start(state()) -> state().
-spec before_terminal_stop(state()) -> state().
-spec after_terminal_stop(state()) -> state().
-spec start(tui()) -> ok.
-spec stop(tui()) -> ok.
-spec request_render(tui()) -> ok.
-spec render_now(tui()) -> ok.
-spec reset_render_state(tui()) -> ok.
-spec invalidate(tui()) -> ok.
-spec make_env(state()) -> env().
-spec flush_render_updates(state()) -> state().
-spec do_render(state()) -> state().
-spec do_stop(state()) -> state().
-spec init({pid(), [{atom(), term()}]}) -> {ok, state()}.
-spec handle_call(call_request(), {pid(), term()}, state()) ->
    {reply, term(), state()} | {noreply, state()}.
-spec handle_cast(cast_message(), state()) -> {noreply, state()}.
-spec handle_info(info_message(), state()) -> {noreply, state()}.

-define(CURSOR_MARKER, <<"\e_pi:c", 7>>).
-define(FAKE_CURSOR_START, <<"\e_pi:fc", 7>>).
-define(FAKE_CURSOR_END, <<"\e_pi:/fc", 7>>).
-define(SEGMENT_RESET, <<"\e[0m\e]8;;", 7>>).

cursor_marker() -> ?CURSOR_MARKER.
fake_cursor_start() -> ?FAKE_CURSOR_START.
fake_cursor_end() -> ?FAKE_CURSOR_END.
segment_reset() -> ?SEGMENT_RESET.

render_fake_cursor(Text) ->
    <<?FAKE_CURSOR_START/binary, Text/binary, ?FAKE_CURSOR_END/binary>>.

starts_at(S, Pos, Prefix) ->
    Pos + byte_size(Prefix) =< byte_size(S) andalso
        binary_part(S, Pos, byte_size(Prefix)) =:= Prefix.

find_sub(S, Pattern, From) ->
    N = byte_size(S),
    M = byte_size(Pattern),
    case true of
        _ when M =:= 0 ->
            min(max(From, 0), N);
        _ when From < 0 ->
            nil;
        _ ->
            find_sub_loop(S, Pattern, N, M, From)
    end.

find_sub_loop(_S, _Pattern, N, M, I) when I + M > N ->
    nil;
find_sub_loop(S, Pattern, N, M, I) ->
    case starts_at(S, I, Pattern) of
        true -> I;
        false -> find_sub_loop(S, Pattern, N, M, I + 1)
    end.

split_on(S, Pattern) ->
    M = byte_size(Pattern),
    N = byte_size(S),
    case M of
        0 -> [S];
        _ -> split_on_loop(S, Pattern, M, N, 0, 0, [])
    end.

split_on_loop(S, Pattern, M, N, Start, Pos, Acc) when Pos =< N - M ->
    case starts_at(S, Pos, Pattern) of
        true ->
            Part = binary_part(S, Start, Pos - Start),
            split_on_loop(S, Pattern, M, N, Pos + M, Pos + M, [Part | Acc]);
        false ->
            split_on_loop(S, Pattern, M, N, Start, Pos + 1, Acc)
    end;
split_on_loop(S, _Pattern, _M, N, Start, _Pos, Acc) ->
    lists:reverse([binary_part(S, Start, N - Start) | Acc]).

remove_all(S, Pattern) ->
    iolist_to_binary(split_on(S, Pattern)).

repeat(_S, N) when N =< 0 -> <<>>;
repeat(S, N) -> binary:copy(S, N).

strip_osc133_prefix(Line) ->
    strip_osc133_loop(Line, byte_size(Line), 0).

strip_osc133_loop(Line, N, Pos) ->
    case
        starts_at(Line, Pos, <<"\e]133;">>) andalso Pos + 7 < N andalso
            osc133_marker(Line, Pos)
    of
        true ->
            C = binary:at(Line, Pos + 7),
            case C of
                7 ->
                    strip_osc133_loop(Line, N, Pos + 8);
                27 ->
                    case Pos + 8 < N andalso binary:at(Line, Pos + 8) =:= $\\ of
                        true -> strip_osc133_loop(Line, N, Pos + 9);
                        false -> drop_prefix(Line, Pos)
                    end;
                _ ->
                    drop_prefix(Line, Pos)
            end;
        false ->
            drop_prefix(Line, Pos)
    end.

osc133_marker(Line, Pos) ->
    lists:member(binary:at(Line, Pos + 6), [$A, $B, $C]).

drop_prefix(Line, 0) -> Line;
drop_prefix(Line, Pos) -> binary_part(Line, Pos, byte_size(Line) - Pos).

drop_focused_fake_cursor(Line) ->
    case
        find_sub(Line, <<?CURSOR_MARKER/binary, ?FAKE_CURSOR_START/binary>>, 0)
    of
        nil ->
            Line;
        Index ->
            Start = Index + byte_size(?CURSOR_MARKER),
            AfterStart = Start + byte_size(?FAKE_CURSOR_START),
            case find_sub(Line, ?FAKE_CURSOR_END, AfterStart) of
                nil ->
                    <<
                        (binary_part(Line, 0, Start))/binary,
                        (binary_part(
                            Line, AfterStart, byte_size(Line) - AfterStart
                        ))/binary
                    >>;
                EndIndex ->
                    <<
                        (binary_part(Line, 0, Start))/binary,
                        (binary_part(Line, AfterStart, EndIndex - AfterStart))/binary,
                        (binary_part(
                            Line,
                            EndIndex + byte_size(?FAKE_CURSOR_END),
                            byte_size(Line) -
                                (EndIndex + byte_size(?FAKE_CURSOR_END))
                        ))/binary
                    >>
            end
    end.

resolve_fake_cursors(Lines, ShowHardwareCursor) ->
    [
        case find_sub(Line0, ?FAKE_CURSOR_START, 0) of
            nil ->
                Line0;
            _ ->
                Line1 =
                    case ShowHardwareCursor of
                        true -> drop_focused_fake_cursor(Line0);
                        false -> Line0
                    end,
                Line2 = split_on(Line1, ?FAKE_CURSOR_START),
                Line3 = join_with(Line2, <<"\e[7m">>),
                Line4 = split_on(Line3, ?FAKE_CURSOR_END),
                join_with(Line4, <<"\e[27m">>)
        end
     || Line0 <- Lines
    ].

join_with([H | T], Sep) ->
    lists:foldl(fun(X, Acc) -> <<Acc/binary, Sep/binary, X/binary>> end, H, T).

extract_cursor_position(Lines, Height) ->
    Count = length(Lines),
    ViewportTop = max(0, Count - Height),
    Arr = list_to_tuple(Lines),
    case extract_cursor_loop(Arr, Count - 1, ViewportTop) of
        {Row, Col, Arr1} -> {{Row, Col}, tuple_to_list(Arr1)};
        nil -> {nil, Lines}
    end.

extract_cursor_loop(Arr, Row, ViewportTop) when Row >= ViewportTop ->
    Line = element(Row + 1, Arr),
    case find_sub(Line, ?CURSOR_MARKER, 0) of
        nil ->
            extract_cursor_loop(Arr, Row - 1, ViewportTop);
        Index ->
            BeforeMarker = binary_part(Line, 0, Index),
            Col = pi_utils:visible_width(BeforeMarker),
            {Row, Col,
                setelement(Row + 1, Arr, remove_all(Line, ?CURSOR_MARKER))}
    end;
extract_cursor_loop(_Arr, _Row, _ViewportTop) ->
    nil.

apply_line_resets(Lines) ->
    [reset_line(Line) || Line <- Lines].

reset_line(Line) ->
    Normalized = pi_utils:normalize_terminal_output(Line),
    Without = remove_all(Normalized, ?CURSOR_MARKER),
    <<Without/binary, ?SEGMENT_RESET/binary>>.

max_render_write_chars() -> 1024 * 1024.
min_render_interval_ms() -> 16.

start_link(Terminal) ->
    start_link(Terminal, []).

start_link(Terminal, Opts) ->
    gen_server:start_link(?MODULE, {Terminal, Opts}, []).

init({Terminal, Opts}) ->
    Module = opt(module, Opts, ?MODULE),
    ShowHardware = opt(show_hardware_cursor, Opts, false),
    {ok, #state{
        module = Module,
        terminal = Terminal,
        stopped = true,
        show_hardware_cursor = ShowHardware,
        clear_on_shrink = false,
        full_redraw_count = 0,
        render_scheduled = false,
        last_render_ns = erlang:monotonic_time(),
        focused = nil,
        input_listeners = [],
        on_debug = nil,
        components = #{},
        next_id = 1,
        intervals = #{},
        children = [],
        previous_lines = [],
        previous_width = 0,
        previous_height = 0,
        cursor_row = 0,
        hardware_cursor_row = 0,
        max_lines_rendered = 0,
        previous_viewport_top = 0,
        layout_tree = nil,
        alt_screen_active = false,
        previous_screen = [],
        scroll_keys_enabled = true,
        primary_scroll_view = nil,
        default_style = nil
    }}.

register(Tui, Module) ->
    register(Tui, Module, []).

register(Tui, Module, Opts) ->
    gen_server:call(Tui, {register_component, Module, Module:init(Opts)}).

render_component(Tui, Component, Width) ->
    gen_server:call(Tui, {render_component, Component, Width}).

handle_input(Tui, Component, Data) ->
    gen_server:call(Tui, {component_input, Component, Data}).

state(Tui) ->
    gen_server:call(Tui, tui_state).

terminal(Tui) ->
    (state(Tui))#state.terminal.

sleep(_Tui, Seconds) ->
    timer:sleep(trunc(Seconds * 1000)).

full_redraws(Tui) ->
    (state(Tui))#state.full_redraw_count.

get_show_hardware_cursor(Tui) ->
    (state(Tui))#state.show_hardware_cursor.

set_show_hardware_cursor(Tui, Enabled) ->
    gen_server:call(Tui, {set_show_hardware_cursor, Enabled}).

get_clear_on_shrink(Tui) ->
    (state(Tui))#state.clear_on_shrink.

set_clear_on_shrink(Tui, Enabled) ->
    gen_server:call(Tui, {set_clear_on_shrink, Enabled}).

get_focused_component(Tui) ->
    (state(Tui))#state.focused.

set_focus(Tui, Component) ->
    gen_server:call(Tui, {set_focus, Component}).

set_on_debug(Tui, F) ->
    gen_server:call(Tui, {set_on_debug, F}).

fork_fiber(Tui, Fun) ->
    gen_server:cast(Tui, {fork_fiber, Fun}).

add_input_listener(Tui, Listener) ->
    gen_server:call(Tui, {add_input_listener, Listener}).

before_terminal_start(S) -> S.
after_terminal_start(S) -> S.

before_terminal_stop(S) ->
    case S#state.previous_lines of
        [] ->
            S;
        PreviousLines ->
            Term = S#state.terminal,
            pi_terminal:write(Term, <<" ">>),
            TargetRow = length(PreviousLines),
            LineDiff = TargetRow - S#state.hardware_cursor_row,
            case true of
                _ when LineDiff > 0 ->
                    pi_terminal:write(
                        Term,
                        <<"\e[", (integer_to_binary(LineDiff))/binary, "B">>
                    );
                _ when LineDiff < 0 ->
                    pi_terminal:write(
                        Term,
                        <<"\e[", (integer_to_binary(-LineDiff))/binary, "A">>
                    );
                _ ->
                    ok
            end,
            pi_terminal:write(Term, <<"\r\n">>),
            S
    end.

after_terminal_stop(S) -> S.

start(Tui) -> gen_server:call(Tui, tui_start).
stop(Tui) -> gen_server:call(Tui, tui_stop).
request_render(Tui) ->
    _ = erlang:send(Tui, request_render),
    ok.
render_now(Tui) -> gen_server:call(Tui, render_now).
reset_render_state(Tui) -> gen_server:call(Tui, reset_render_state).
invalidate(Tui) ->
    _ = erlang:send(Tui, invalidate),
    ok.

make_env(S) ->
    Term = S#state.terminal,
    pi_env:make(
        pi_terminal:rows(Term),
        pi_terminal:columns(Term),
        S#state.components
    ).

flush_render_updates(S) ->
    S#state{
        components = maps:merge(S#state.components, pi_env:take_updates())
    }.

handle_call({register_component, Module, ComponentState}, _From, S) ->
    Id = S#state.next_id,
    Component = #{id => Id, module => Module, tui => self()},
    {reply, Component, S#state{
        components = maps:put(
            Id, {Module, ComponentState}, S#state.components
        ),
        next_id = Id + 1
    }};
handle_call({component_state, Id}, _From, S) ->
    case maps:find(Id, S#state.components) of
        {ok, {_Module, State}} -> {reply, State, S};
        error -> {reply, nil, S}
    end;
handle_call({render_component, Component, Width}, _From, S) ->
    Env = make_env(S),
    pi_env:clear_updates(),
    Lines = pi_env:render_component(Env, Component, Width),
    {reply, Lines, flush_render_updates(S)};
handle_call({component_input, Component, Data}, _From, S) ->
    Id = maps:get(id, Component),
    case maps:find(Id, S#state.components) of
        {ok, {Module, ComponentState}} ->
            case erlang:function_exported(Module, handle_input, 3) of
                true ->
                    Env = make_env(S),
                    pi_env:clear_updates(),
                    ComponentState1 = Module:handle_input(
                        ComponentState, Data, Env
                    ),
                    Components =
                        maps:put(
                            Id,
                            {Module, ComponentState1},
                            maps:merge(
                                S#state.components,
                                pi_env:take_updates()
                            )
                        ),
                    {reply, ok, S#state{components = Components}};
                false ->
                    {reply, ok, S}
            end;
        error ->
            {reply, ok, S}
    end;
handle_call(tui_state, _From, S) ->
    {reply, S, S};
handle_call({set_show_hardware_cursor, Enabled}, _From, S) ->
    case S#state.show_hardware_cursor =/= Enabled of
        true ->
            S1 = S#state{show_hardware_cursor = Enabled},
            case Enabled of
                false -> pi_terminal:hide_cursor(S1#state.terminal);
                true -> ok
            end,
            {reply, ok, schedule_render(S1)};
        false ->
            {reply, ok, S}
    end;
handle_call({set_clear_on_shrink, Enabled}, _From, S) ->
    {reply, ok, S#state{clear_on_shrink = Enabled}};
handle_call({set_focus, Component}, _From, S) ->
    S1 = apply_focused(S, S#state.focused, false),
    S2 = S1#state{focused = Component},
    S3 = apply_focused(S2, Component, true),
    {reply, ok, S3};
handle_call({set_on_debug, F}, _From, S) ->
    {reply, ok, S#state{on_debug = F}};
handle_call({module_call, Msg}, _From, S) ->
    Module = S#state.module,
    case erlang:function_exported(Module, handle_msg, 2) of
        true -> Module:handle_msg(Msg, S);
        false -> {reply, {error, unknown_call}, S}
    end;
handle_call({add_input_listener, Listener}, _From, S) ->
    Tui = self(),
    Id = make_ref(),
    S1 = S#state{
        input_listeners = S#state.input_listeners ++ [{Id, Listener}]
    },
    Remover = fun() -> gen_server:cast(Tui, {remove_input_listener, Id}) end,
    {reply, Remover, S1};
handle_call(tui_start, _From, S) ->
    Module = S#state.module,
    S1 = S#state{stopped = false},
    S2 = Module:before_terminal_start(S1),
    Me = self(),
    OnInput = fun(Data) -> erlang:send(Me, {terminal_input, Data}) end,
    OnResize = fun() -> erlang:send(Me, request_render) end,
    pi_terminal:start(S2#state.terminal, OnInput, OnResize),
    S3 = Module:after_terminal_start(S2),
    pi_terminal:hide_cursor(S3#state.terminal),
    {reply, ok, schedule_render(S3)};
handle_call(tui_stop, _From, S) ->
    {reply, ok, do_stop(S)};
handle_call(render_now, _From, S) ->
    Module = S#state.module,
    {reply, ok, Module:do_render(S)};
handle_call(reset_render_state, _From, S) ->
    {reply, ok, S#state{
        previous_lines = [],
        previous_width = -1,
        previous_height = -1,
        cursor_row = 0,
        hardware_cursor_row = 0,
        max_lines_rendered = 0,
        previous_viewport_top = 0
    }}.

handle_cast({update_component, Id, Fun}, S) ->
    case maps:find(Id, S#state.components) of
        {ok, {Module, ComponentState}} ->
            S1 = S#state{
                components = maps:put(
                    Id, {Module, Fun(ComponentState)}, S#state.components
                )
            },
            {noreply, schedule_render(S1)};
        error ->
            {noreply, S}
    end;
handle_cast({remove_input_listener, Id}, S) ->
    Listeners = [E || E = {I, _} <- S#state.input_listeners, I =/= Id],
    {noreply, S#state{input_listeners = Listeners}};
handle_cast({fork_fiber, Fun}, S) ->
    _ =
        case S#state.stopped of
            false -> _ = erlang:spawn(Fun);
            true -> ok
        end,
    {noreply, S}.

handle_info({terminal_input, Data}, S) ->
    {noreply, handle_terminal_input(S, Data)};
handle_info(request_render, S) ->
    {noreply, schedule_render(S)};
handle_info(maybe_render, S) ->
    case S#state.stopped of
        true ->
            {noreply, S#state{render_scheduled = false}};
        false ->
            ElapsedMs = erlang:convert_time_unit(
                erlang:monotonic_time() - S#state.last_render_ns,
                native,
                millisecond
            ),
            case ElapsedMs >= min_render_interval_ms() of
                true ->
                    Module = S#state.module,
                    {noreply,
                        Module:do_render(S#state{render_scheduled = false})};
                false ->
                    erlang:send_after(
                        max(1, min_render_interval_ms() - ElapsedMs),
                        self(),
                        maybe_render
                    ),
                    {noreply, S}
            end
    end;
handle_info({start_interval, Id, IntervalMs}, S) ->
    case maps:is_key(Id, S#state.components) of
        true -> {noreply, schedule_interval(S, Id, IntervalMs)};
        false -> {noreply, S}
    end;
handle_info({stop_interval, Id}, S) ->
    case maps:get(Id, S#state.intervals, nil) of
        {Timer, _Ms} ->
            _ = erlang:cancel_timer(Timer),
            ok;
        nil ->
            ok
    end,
    {noreply, S#state{intervals = maps:remove(Id, S#state.intervals)}};
handle_info({interval_tick, Id}, S) ->
    case maps:find(Id, S#state.intervals) of
        {ok, {_Timer, Ms}} ->
            case maps:find(Id, S#state.components) of
                {ok, {Module, ComponentState}} ->
                    ComponentState1 =
                        case erlang:function_exported(Module, tick, 1) of
                            true -> Module:tick(ComponentState);
                            false -> ComponentState
                        end,
                    S1 = S#state{
                        components = maps:put(
                            Id,
                            {Module, ComponentState1},
                            S#state.components
                        )
                    },
                    Timer = erlang:send_after(Ms, self(), {interval_tick, Id}),
                    S2 = S1#state{
                        intervals = maps:put(
                            Id, {Timer, Ms}, S1#state.intervals
                        )
                    },
                    {noreply, schedule_render(S2)};
                error ->
                    {noreply, S}
            end;
        error ->
            {noreply, S}
    end;
handle_info(invalidate, S) ->
    Components = maps:map(
        fun(_Id, {Module, ComponentState}) ->
            case erlang:function_exported(Module, invalidate, 1) of
                true -> {Module, Module:invalidate(ComponentState)};
                false -> {Module, ComponentState}
            end
        end,
        S#state.components
    ),
    {noreply, schedule_render(S#state{components = Components})};
handle_info(_Info, S) ->
    {noreply, S}.

do_stop(S) ->
    Module = S#state.module,
    S1 = S#state{stopped = true},
    S2 = Module:before_terminal_stop(S1),
    pi_terminal:show_cursor(S2#state.terminal),
    pi_terminal:stop(S2#state.terminal),
    Module:after_terminal_stop(S2).

schedule_render(S) ->
    case S#state.render_scheduled of
        true ->
            S;
        false ->
            erlang:send_after(min_render_interval_ms(), self(), maybe_render),
            S#state{render_scheduled = true}
    end.

schedule_interval(S, Id, Ms) ->
    case maps:get(Id, S#state.intervals, nil) of
        {OldTimer, _} ->
            _ = erlang:cancel_timer(OldTimer),
            ok;
        nil ->
            ok
    end,
    Timer = erlang:send_after(Ms, self(), {interval_tick, Id}),
    S#state{intervals = maps:put(Id, {Timer, Ms}, S#state.intervals)}.

apply_focused(S, Component, Focused) ->
    case Component of
        #{id := Id, module := Module} ->
            case maps:find(Id, S#state.components) of
                {ok, {Module, ComponentState}} ->
                    case erlang:function_exported(Module, set_focused, 2) of
                        true ->
                            New = Module:set_focused(ComponentState, Focused),
                            S#state{
                                components = maps:put(
                                    Id, {Module, New}, S#state.components
                                )
                            };
                        false ->
                            S
                    end;
                _ ->
                    S
            end;
        nil ->
            S
    end.

handle_terminal_input(S, Data) ->
    case S#state.stopped of
        true ->
            S;
        false ->
            Module = S#state.module,
            {Consumed, S1} =
                case erlang:function_exported(Module, handle_input, 2) of
                    true -> Module:handle_input(S, Data);
                    false -> {false, S}
                end,
            case Consumed of
                true ->
                    S1;
                false ->
                    {Current, Consumed1} = run_listeners(
                        S1#state.input_listeners, Data
                    ),
                    case Consumed1 orelse Current =:= <<>> of
                        true ->
                            S1;
                        false ->
                            case S1#state.on_debug of
                                OnDebug when is_function(OnDebug, 0) ->
                                    case
                                        pi_keys:matches_key(
                                            Current, <<"shift+ctrl+d">>
                                        )
                                    of
                                        true ->
                                            OnDebug(),
                                            S1;
                                        false ->
                                            dispatch_input_to_focused(
                                                S1, Current
                                            )
                                    end;
                                nil ->
                                    dispatch_input_to_focused(S1, Current)
                            end
                    end
            end
    end.

dispatch_input_to_focused(S, Current) ->
    case S#state.focused of
        #{id := Id, module := FModule} ->
            S1 = dispatch_input(S, Id, FModule, Current),
            Module = S1#state.module,
            Module:do_render(S1);
        nil ->
            S
    end.

dispatch_input(S, Id, Module, Data) ->
    case erlang:function_exported(Module, handle_input, 3) of
        true ->
            case maps:find(Id, S#state.components) of
                {ok, {Module, ComponentState}} ->
                    Env = make_env(S),
                    pi_env:clear_updates(),
                    ComponentState1 = Module:handle_input(
                        ComponentState, Data, Env
                    ),
                    Components =
                        maps:put(
                            Id,
                            {Module, ComponentState1},
                            maps:merge(
                                S#state.components,
                                pi_env:take_updates()
                            )
                        ),
                    S#state{components = Components};
                error ->
                    S
            end;
        false ->
            S
    end.

run_listeners(Listeners, Data) ->
    run_listeners(Listeners, Data, false).

run_listeners([], Current, Consumed) ->
    {Current, Consumed};
run_listeners([{_Id, Listener} | Rest], Current, Consumed) ->
    case Listener(Current) of
        consume -> {Current, true};
        {rewrite, Data} -> run_listeners(Rest, Data, Consumed);
        continue -> run_listeners(Rest, Current, Consumed)
    end.

opt(Key, Opts, Default) ->
    case lists:keyfind(Key, 1, Opts) of
        {Key, Value} -> Value;
        false -> Default
    end.

do_render(S) ->
    pi_tui_render:do_render(S).
