-module(baymax_palette_view).

-export([init/1, new/3, filter/1, list/1, handle_input/3, render/3]).

-spec init([{atom(), term()}]) -> map().
-spec new(pi_tui:tui(), pi_component:component(), pi_component:component()) ->
    pi_component:component().
-spec filter(pi_component:component()) -> pi_component:component().
-spec list(pi_component:component()) -> pi_component:component().
-spec handle_input(map(), binary(), pi_env:env()) -> map().
-spec render(map(), integer(), pi_env:env()) -> {[binary()], map()}.

init(Opts) ->
    #{filter => fetch(filter, Opts), list => fetch(list, Opts)}.

new(Tui, Filter, List) ->
    pi_tui:register(Tui, ?MODULE, [{filter, Filter}, {list, List}]).

filter(Component) ->
    maps:get(filter, pi_component:state(Component)).

list(Component) ->
    maps:get(list, pi_component:state(Component)).

handle_input(S, Data, Env) ->
    Filter = maps:get(filter, S),
    List = maps:get(list, S),
    case select_key(Data) of
        true ->
            pi_env:handle_input(Env, List, Data);
        false ->
            pi_env:handle_input(Env, Filter, Data),
            Value = maps:get(value, pi_env:component_state(Env, Filter)),
            pi_env:update_component(
                Env,
                List,
                fun(State) -> pi_select_list:set_filter_state(State, Value) end
            )
    end,
    S.

render(S, Width, Env) ->
    Filter = maps:get(filter, S),
    List = maps:get(list, S),
    FilterLines = pi_env:render_component(Env, Filter, Width),
    ListLines = pi_env:render_component(Env, List, Width),
    {FilterLines ++ ListLines, S}.

select_key(Data) ->
    pi_keybindings:matches(Data, <<"tui.select.up">>) orelse
        pi_keybindings:matches(Data, <<"tui.select.down">>) orelse
        pi_keybindings:matches(Data, <<"tui.select.confirm">>) orelse
        pi_keybindings:matches(Data, <<"tui.select.cancel">>) orelse
        pi_keys:matches_key(Data, <<"pageup">>) orelse
        pi_keys:matches_key(Data, <<"pagedown">>).

fetch(Key, Opts) ->
    case lists:keyfind(Key, 1, Opts) of
        {Key, Value} -> Value;
        false -> erlang:error({missing_option, Key})
    end.
