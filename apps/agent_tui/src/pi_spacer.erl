-module(pi_spacer).

-export([init/1, new/2, set_lines/2, render/3]).

-spec init([{atom(), term()}]) -> map().
-spec new(pi_tui:tui(), [{atom(), term()}]) -> pi_component:component().
-spec set_lines(pi_component:component(), non_neg_integer()) -> ok.
-spec render(map(), integer(), pi_env:env()) -> {[binary()], map()}.

init(Opts) ->
    #{lines => opt(lines, Opts, 1)}.

new(Tui, Opts) ->
    pi_tui:register(Tui, ?MODULE, Opts).

set_lines(Component, N) ->
    pi_component:update(Component, fun(State) -> State#{lines := N} end).

render(State, _Width, _Env) ->
    {lists:duplicate(maps:get(lines, State), <<>>), State}.

opt(Key, Opts, Default) ->
    case lists:keyfind(Key, 1, Opts) of
        {Key, Value} -> Value;
        false -> Default
    end.
