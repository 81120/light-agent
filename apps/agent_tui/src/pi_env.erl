-module(pi_env).

-export([
    make/3,
    component_state/2,
    has_component/2,
    update_component/3,
    render_component/3,
    handle_input/3,
    set_focused/3,
    clear_updates/0,
    take_updates/0
]).

-export_type([env/0, updates/0]).

-type env() :: #{
    rows := non_neg_integer(),
    columns := non_neg_integer(),
    components := #{integer() => {module(), map()}}
}.
-type updates() :: #{integer() => {module(), map()}}.

-spec make(
    non_neg_integer(),
    non_neg_integer(),
    #{integer() => {module(), map()}}
) -> env().
-spec component_state(env(), pi_component:component()) -> map().
-spec has_component(env(), pi_component:component()) -> boolean().
-spec update_component(
    env(),
    pi_component:component(),
    fun((map()) -> map())
) -> ok.
-spec render_component(env(), pi_component:component(), integer()) ->
    [binary()].
-spec handle_input(env(), pi_component:component(), binary()) -> ok.
-spec set_focused(env(), pi_component:component(), boolean()) -> ok.
-spec clear_updates() -> ok.
-spec take_updates() -> updates().

-define(JOURNAL, agent_tui_env_updates).

make(Rows, Columns, Components) ->
    #{rows => Rows, columns => Columns, components => Components}.

component_state(Env, #{id := Id}) ->
    case maps:find(Id, journal()) of
        {ok, {_Module, State}} ->
            State;
        error ->
            case maps:find(Id, maps:get(components, Env)) of
                {ok, {_Module, State}} -> State;
                error -> erlang:error({unknown_component, Id})
            end
    end.

has_component(Env, #{id := Id}) ->
    maps:is_key(Id, journal()) orelse
        maps:is_key(Id, maps:get(components, Env)).

update_component(Env, Component, Fun) ->
    Id = maps:get(id, Component),
    Module = maps:get(module, Component),
    journal_put(Id, {Module, Fun(component_state(Env, Component))}),
    ok.

render_component(Env, Component, Width) ->
    Id = maps:get(id, Component),
    Module = maps:get(module, Component),
    State = component_state(Env, Component),
    {Lines, State1} = Module:render(State, max(1, Width), Env),
    journal_put(Id, {Module, State1}),
    Lines.

handle_input(Env, Component, Data) ->
    Module = maps:get(module, Component),
    case erlang:function_exported(Module, handle_input, 3) of
        true ->
            update_component(
                Env,
                Component,
                fun(S) -> Module:handle_input(S, Data, Env) end
            );
        false ->
            ok
    end,
    ok.

set_focused(Env, Component, Focused) ->
    Module = maps:get(module, Component),
    case erlang:function_exported(Module, set_focused, 2) of
        true ->
            update_component(
                Env,
                Component,
                fun(S) -> Module:set_focused(S, Focused) end
            );
        false ->
            ok
    end,
    ok.

clear_updates() ->
    _ = erlang:erase(?JOURNAL),
    ok.

take_updates() ->
    Updates = journal(),
    erlang:erase(?JOURNAL),
    Updates.

journal() ->
    case erlang:get(?JOURNAL) of
        undefined -> #{};
        Updates -> Updates
    end.

journal_put(Id, Entry) ->
    erlang:put(?JOURNAL, maps:put(Id, Entry, journal())).
