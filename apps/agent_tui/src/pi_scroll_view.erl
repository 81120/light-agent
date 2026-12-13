-module(pi_scroll_view).

-export([
    new/1, new/2,
    init/0, init/1,
    scroll_top/1,
    content_height/1,
    viewport_height/1,
    is_following_end/1,
    follow_end/1,
    update_layout/3,
    scroll_to/2,
    scroll_by/2,
    scroll_to_start/1,
    scroll_to_end/1,
    scroll_to_state/2,
    scroll_by_state/2,
    scroll_to_start_state/1,
    scroll_to_end_state/1,
    update_layout_state/3
]).

-spec new(pi_tui:tui()) -> pi_component:component().
-spec new(pi_tui:tui(), [{atom(), term()}]) -> pi_component:component().
-spec init() -> map().
-spec init([{atom(), term()}]) -> map().
-spec scroll_top(pi_component:component()) -> non_neg_integer().
-spec content_height(pi_component:component()) -> non_neg_integer().
-spec viewport_height(pi_component:component()) -> non_neg_integer().
-spec is_following_end(pi_component:component()) -> boolean().
-spec follow_end(pi_component:component()) -> boolean().
-spec update_layout(
    pi_component:component(),
    non_neg_integer(),
    non_neg_integer()
) -> ok.
-spec scroll_to(pi_component:component(), integer()) -> ok.
-spec scroll_by(pi_component:component(), integer()) -> integer().
-spec scroll_to_start(pi_component:component()) -> ok.
-spec scroll_to_end(pi_component:component()) -> ok.
-spec scroll_to_state(map(), integer()) -> map().
-spec scroll_by_state(map(), integer()) -> {map(), integer()}.
-spec scroll_to_start_state(map()) -> map().
-spec scroll_to_end_state(map()) -> map().
-spec update_layout_state(map(), non_neg_integer(), non_neg_integer()) -> map().

new(Tui) ->
    new(Tui, []).

new(Tui, Opts) ->
    pi_tui:register(Tui, ?MODULE, Opts).

init() ->
    init([]).

init(Opts) ->
    FollowEnd = opt(follow_end, Opts, true),
    #{
        scroll_top => 0,
        content_height => 0,
        viewport_height => 0,
        following_end => FollowEnd,
        follow_end => FollowEnd
    }.

scroll_top(Component) ->
    maps:get(scroll_top, state(Component)).

content_height(Component) ->
    maps:get(content_height, state(Component)).

viewport_height(Component) ->
    maps:get(viewport_height, state(Component)).

is_following_end(Component) ->
    maps:get(following_end, state(Component)).

follow_end(Component) ->
    maps:get(follow_end, state(Component)).

update_layout(Component, ContentHeight, ViewportHeight) ->
    pi_component:update(
        Component,
        fun(State) ->
            update_layout_state(State, ContentHeight, ViewportHeight)
        end
    ).

scroll_to(Component, Requested) ->
    pi_component:update(
        Component,
        fun(State) -> scroll_to_state(State, Requested) end
    ).

scroll_by(Component, Lines) ->
    State = state(Component),
    {State1, Moved} = scroll_by_state(State, Lines),
    pi_component:update(Component, fun(_) -> State1 end),
    Lines - Moved.

scroll_to_start(Component) ->
    pi_component:update(Component, fun scroll_to_start_state/1).

scroll_to_end(Component) ->
    pi_component:update(Component, fun scroll_to_end_state/1).

scroll_to_state(State, Requested) ->
    MaxTop = max_scroll_top(State),
    Next = max(0, min(MaxTop, Requested)),
    State#{
        scroll_top := Next,
        following_end := maps:get(follow_end, State) andalso Next =:= MaxTop
    }.

scroll_by_state(State, 0) ->
    {State, 0};
scroll_by_state(State, Lines) ->
    MaxTop = max_scroll_top(State),
    Start =
        case maps:get(following_end, State) of
            true -> MaxTop;
            false -> maps:get(scroll_top, State)
        end,
    Next = max(0, min(MaxTop, Start + Lines)),
    Moved = Next - Start,
    {
        State#{
            scroll_top := Next,
            following_end := maps:get(follow_end, State) andalso Next =:= MaxTop
        },
        Moved
    }.

scroll_to_start_state(State) ->
    State#{
        scroll_top := 0,
        following_end := maps:get(follow_end, State) andalso
            maps:get(content_height, State) =< maps:get(viewport_height, State)
    }.

scroll_to_end_state(State) ->
    State#{
        scroll_top := max_scroll_top(State),
        following_end := maps:get(follow_end, State)
    }.

update_layout_state(State, ContentHeight, ViewportHeight) ->
    State1 = State#{
        content_height := max(0, ContentHeight),
        viewport_height := max(0, ViewportHeight)
    },
    MaxTop = max_scroll_top(State1),
    State2 =
        case maps:get(following_end, State1) of
            true ->
                State1#{scroll_top := MaxTop};
            false ->
                State1#{
                    scroll_top := max(
                        0, min(maps:get(scroll_top, State1), MaxTop)
                    )
                }
        end,
    case
        maps:get(follow_end, State2) andalso
            maps:get(scroll_top, State2) =:= MaxTop
    of
        true -> State2#{following_end := true};
        false -> State2
    end.

state(Component) ->
    pi_component:state(Component).

max_scroll_top(State) ->
    max(0, maps:get(content_height, State) - maps:get(viewport_height, State)).

opt(Key, Opts, Default) ->
    case lists:keyfind(Key, 1, Opts) of
        {Key, Value} -> Value;
        false -> Default
    end.
