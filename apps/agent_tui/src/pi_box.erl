-module(pi_box).

-export([
    init/1,
    new/2,
    add_child/2,
    remove_child/2,
    clear/1,
    children/1,
    set_bg_fn/2,
    set_padding_x/2,
    invalidate/1,
    render/3,
    render_child_lines/4
]).

-spec init([{atom(), term()}]) -> map().
-spec new(pi_tui:tui(), [{atom(), term()}]) -> pi_component:component().
-spec add_child(pi_component:component(), pi_component:component()) -> ok.
-spec remove_child(pi_component:component(), pi_component:component()) -> ok.
-spec clear(pi_component:component()) -> ok.
-spec children(pi_component:component()) -> [pi_component:component()].
-spec set_bg_fn(
    pi_component:component(),
    fun((binary()) -> binary()) | nil
) -> ok.
-spec set_padding_x(pi_component:component(), integer()) -> ok.
-spec invalidate(pi_component:component()) -> ok.
-spec render(map(), integer(), pi_env:env()) -> {[binary()], map()}.
-spec render_child_lines(
    pi_env:env(),
    [pi_component:component()],
    integer(),
    map() | nil
) -> map().

init(Opts) ->
    #{
        children => [],
        padding_x => opt(padding_x, Opts, 1),
        padding_y => opt(padding_y, Opts, 1),
        bg_fn => opt(bg_fn, Opts, nil),
        cache => nil,
        child_lines => nil
    }.

new(Tui, Opts) ->
    pi_tui:register(Tui, ?MODULE, Opts).

add_child(Component, Child) ->
    pi_component:update(
        Component,
        fun(State) ->
            invalidate_cache(State#{
                children := maps:get(children, State) ++ [Child]
            })
        end
    ).

remove_child(Component, Child) ->
    pi_component:update(
        Component,
        fun(State) ->
            Remaining = [C || C <- maps:get(children, State), C =/= Child],
            invalidate_cache(State#{children := Remaining})
        end
    ).

clear(Component) ->
    pi_component:update(
        Component,
        fun(State) -> invalidate_cache(State#{children := []}) end
    ).

children(Component) ->
    maps:get(children, pi_component:state(Component)).

set_bg_fn(Component, BgFn) ->
    pi_component:update(
        Component,
        fun(State) -> State#{bg_fn := BgFn} end
    ).

set_padding_x(Component, N) ->
    pi_component:update(
        Component,
        fun(State) -> invalidate_cache(State#{padding_x := N}) end
    ).

invalidate(Component) ->
    pi_component:update(Component, fun invalidate_cache/1).

render(State, Width, Env) ->
    case maps:get(children, State) of
        [] ->
            {[], State};
        Children ->
            ContentWidth = max(1, Width - maps:get(padding_x, State) * 2),
            ChildLines =
                render_child_lines(
                    Env, Children, ContentWidth, maps:get(child_lines, State)
                ),
            ClLines = maps:get(lines, ChildLines),
            case ClLines of
                [] ->
                    {[], State#{child_lines := ChildLines}};
                _ ->
                    BgSample =
                        case maps:get(bg_fn, State) of
                            nil -> nil;
                            BgFn -> BgFn(<<"test">>)
                        end,
                    Cache = maps:get(cache, State),
                    CacheHit =
                        case Cache of
                            #{
                                child_lines := CCL,
                                width := CW,
                                bg_sample := CBS
                            } ->
                                CCL =:= ChildLines andalso CW =:= Width andalso
                                    CBS =:= BgSample;
                            nil ->
                                false
                        end,
                    {Result, State1} =
                        case CacheHit of
                            true ->
                                {maps:get(lines, Cache), State};
                            false ->
                                TopPadding =
                                    lists:duplicate(
                                        maps:get(padding_y, State),
                                        apply_bg(State, <<>>, Width)
                                    ),
                                Content =
                                    [
                                        apply_bg(
                                            State,
                                            <<
                                                (binary:copy(
                                                    <<" ">>,
                                                    maps:get(padding_x, State)
                                                ))/binary,
                                                Line/binary
                                            >>,
                                            Width
                                        )
                                     || Line <- ClLines
                                    ],
                                BottomPadding =
                                    lists:duplicate(
                                        maps:get(padding_y, State),
                                        apply_bg(State, <<>>, Width)
                                    ),
                                ResultLines =
                                    TopPadding ++ Content ++ BottomPadding,
                                CacheMap = #{
                                    child_lines => ChildLines,
                                    width => Width,
                                    bg_sample => BgSample,
                                    lines => ResultLines
                                },
                                {ResultLines, State#{cache := CacheMap}}
                        end,
                    {Result, State1#{child_lines := ChildLines}}
            end
    end.

render_child_lines(Env, Children, Width, Previous) ->
    Parts = [pi_env:render_component(Env, Child, Width) || Child <- Children],
    Unchanged =
        case Previous of
            #{width := PWidth, children := PrevChildren, parts := PrevParts} ->
                PWidth =:= Width andalso PrevChildren =:= Children andalso
                    PrevParts =:= Parts;
            _ ->
                false
        end,
    case Unchanged of
        true ->
            Previous;
        false ->
            #{
                width => Width,
                children => Children,
                parts => Parts,
                lines => lists:flatten(Parts)
            }
    end.

invalidate_cache(State) ->
    State#{cache := nil, child_lines := nil}.

apply_bg(State, Line, Width) ->
    VisLen = pi_utils:visible_width(Line),
    PadNeeded = max(0, Width - VisLen),
    Padded = <<Line/binary, (binary:copy(<<" ">>, PadNeeded))/binary>>,
    case maps:get(bg_fn, State) of
        nil -> Padded;
        BgFn -> BgFn(Padded)
    end.

opt(Key, Opts, Default) ->
    case lists:keyfind(Key, 1, Opts) of
        {Key, Value} -> Value;
        false -> Default
    end.
