-module(pi_markdown).

-export([
    init/1,
    new/1, new/2,
    set_text/2,
    set_text_state/2,
    invalidate/1,
    get_text/1,
    render/3
]).

-spec init([{atom(), term()}]) -> map().
-spec new(pi_tui:tui()) -> pi_component:component().
-spec new(pi_tui:tui(), [{atom(), term()}]) -> pi_component:component().
-spec set_text(pi_component:component(), binary()) -> ok.
-spec set_text_state(map(), binary()) -> map().
-spec invalidate(pi_component:component()) -> ok.
-spec get_text(pi_component:component()) -> binary().
-spec render(map(), integer(), pi_env:env()) -> {[binary()], map()}.

init(Opts) ->
    #{
        source => opt(text_value, Opts, <<>>),
        cached_width => nil,
        cached_lines => nil
    }.

new(Tui) ->
    new(Tui, []).

new(Tui, Opts) ->
    pi_tui:register(Tui, ?MODULE, Opts).

set_text(Component, NewText) ->
    pi_component:update(
        Component,
        fun(State) -> set_text_state(State, NewText) end
    ).

set_text_state(State, NewText) ->
    case maps:get(source, State) =:= NewText of
        true ->
            State;
        false ->
            State#{source := NewText, cached_width := nil, cached_lines := nil}
    end.

invalidate(Component) ->
    pi_component:update(
        Component,
        fun(State) -> State#{cached_width := nil, cached_lines := nil} end
    ).

get_text(Component) ->
    maps:get(source, pi_component:state(Component)).

render(State, Width, _Env) ->
    case
        maps:get(cached_width, State) =:= Width andalso
            maps:get(cached_lines, State) =/= nil
    of
        true ->
            {maps:get(cached_lines, State), State};
        false ->
            Lines = pi_markdown_render:render_markdown(
                Width, maps:get(source, State)
            ),
            {Lines, State#{cached_width := Width, cached_lines := Lines}}
    end.

opt(Key, Opts, Default) ->
    case lists:keyfind(Key, 1, Opts) of
        {Key, Value} -> Value;
        false -> Default
    end.
