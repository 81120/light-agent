-module(pi_component).

-export([
    update/2,
    state/1,
    render/2,
    handle_input/2,
    invalidate/1,
    start_interval/2,
    stop_interval/1
]).

-export_type([component/0, state/0]).

-type component() :: #{id := integer(), module := module(), tui := pid()}.
-type state() :: map().

-spec update(component(), fun((state()) -> state())) -> ok.
-spec state(component()) -> state().
-spec render(component(), integer()) -> [binary()].
-spec handle_input(component(), binary()) -> ok.
-spec invalidate(component()) -> ok.
-spec start_interval(component(), pos_integer()) -> ok.
-spec stop_interval(component()) -> ok.

update(#{tui := Tui, id := Id}, Fun) when is_function(Fun, 1) ->
    gen_server:cast(Tui, {update_component, Id, Fun}),
    ok.

state(#{tui := Tui, id := Id}) ->
    case is_pid(Tui) andalso Tui =:= self() of
        true ->
            erlang:error(<<"Component.state/1 called from the TUI process">>);
        false ->
            gen_server:call(Tui, {component_state, Id})
    end.

render(#{tui := Tui} = Component, Width) ->
    pi_tui:render_component(Tui, Component, Width).

handle_input(#{tui := Tui} = Component, Data) ->
    pi_tui:handle_input(Tui, Component, Data).

invalidate(#{module := Module} = Component) ->
    case erlang:function_exported(Module, invalidate, 1) of
        true ->
            update(Component, fun Module:invalidate/1);
        false ->
            ok
    end.

start_interval(#{tui := Tui, id := Id}, IntervalMs) when
    is_integer(IntervalMs), IntervalMs > 0
->
    erlang:send(Tui, {start_interval, Id, IntervalMs}),
    ok.

stop_interval(#{tui := Tui, id := Id}) ->
    erlang:send(Tui, {stop_interval, Id}),
    ok.
