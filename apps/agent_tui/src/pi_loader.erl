-module(pi_loader).

-export([
    default_frames/0,
    default_interval_ms/0,
    init/1,
    new/3, new/4,
    start/1,
    stop/1,
    set_message/2,
    invalidate/1,
    set_indicator/2,
    tick/1,
    render/3
]).

-spec default_frames() -> [binary()].
-spec default_interval_ms() -> pos_integer().
-spec init([{atom(), term()}]) -> map().
-spec new(
    pi_tui:tui(),
    fun((binary()) -> binary()),
    fun((binary()) -> binary())
) -> pi_component:component().
-spec new(
    pi_tui:tui(),
    fun((binary()) -> binary()),
    fun((binary()) -> binary()),
    [{atom(), term()}]
) ->
    pi_component:component().
-spec start(pi_component:component()) -> ok.
-spec stop(pi_component:component()) -> ok.
-spec set_message(pi_component:component(), binary()) -> ok.
-spec invalidate(pi_component:component()) -> ok.
-spec set_indicator(pi_component:component(), map() | nil) -> ok.
-spec tick(map()) -> map().
-spec render(map(), integer(), pi_env:env()) -> {[binary()], map()}.

default_frames() ->
    [
        <<16#280B/utf8>>,
        <<16#2819/utf8>>,
        <<16#2839/utf8>>,
        <<16#2838/utf8>>,
        <<16#283C/utf8>>,
        <<16#2834/utf8>>,
        <<16#2826/utf8>>,
        <<16#2827/utf8>>,
        <<16#2807/utf8>>,
        <<16#280F/utf8>>
    ].

default_interval_ms() ->
    80.

init(Opts) ->
    SpinnerFn = fetch(spinner_color_fn, Opts),
    MessageFn = fetch(message_color_fn, Opts),
    State0 =
        #{
            spinner_color_fn => SpinnerFn,
            message_color_fn => MessageFn,
            frames => default_frames(),
            interval_ms => default_interval_ms(),
            current_frame => 0,
            animation_running => false,
            render_indicator_verbatim => false,
            message => opt(message, Opts, <<"Loading...">>),
            text => <<>>,
            padding_x => 1,
            padding_y => 0,
            bg_fn => nil,
            cached_text => nil,
            cached_width => nil,
            cached_lines => nil
        },
    State1 = set_indicator_state(State0, opt(indicator, Opts, nil)),
    update_display(State1).

new(Tui, SpinnerColorFn, MessageColorFn) ->
    new(Tui, SpinnerColorFn, MessageColorFn, []).

new(Tui, SpinnerColorFn, MessageColorFn, Opts) ->
    Merged = [
        {spinner_color_fn, SpinnerColorFn},
        {message_color_fn, MessageColorFn}
        | [
            P
         || P <- Opts,
            element(1, P) =/= spinner_color_fn,
            element(1, P) =/= message_color_fn
        ]
    ],
    pi_tui:register(Tui, ?MODULE, Merged).

start(Component) ->
    pi_component:update(Component, fun update_display/1),
    restart_animation(Component).

stop(Component) ->
    pi_component:stop_interval(Component),
    pi_component:update(
        Component,
        fun(State) -> State#{animation_running := false} end
    ).

set_message(Component, NewMessage) ->
    pi_component:update(
        Component,
        fun(State) -> update_display(State#{message := NewMessage}) end
    ).

invalidate(Component) ->
    pi_component:update(
        Component,
        fun(State) -> update_display(drop_cache(State)) end
    ).

set_indicator(Component, nil) ->
    pi_component:update(
        Component,
        fun(State) ->
            set_indicator_state(
                State#{
                    render_indicator_verbatim := false,
                    frames := default_frames(),
                    interval_ms := default_interval_ms(),
                    current_frame := 0
                },
                nil
            )
        end
    ),
    start(Component);
set_indicator(Component, Indicator) when is_map(Indicator) ->
    pi_component:update(
        Component,
        fun(State) ->
            set_indicator_state(State#{current_frame := 0}, Indicator)
        end
    ),
    start(Component).

tick(State) ->
    Frames = maps:get(frames, State),
    update_display(
        State#{
            current_frame := (maps:get(current_frame, State) + 1) rem
                length(Frames)
        }
    ).

render(State, Width, _Env) ->
    {Lines, State1} = pi_text:render_impl(State, Width),
    {[<<>> | Lines], State1}.

set_indicator_state(State, nil) ->
    State#{
        render_indicator_verbatim := false,
        frames := default_frames(),
        interval_ms := default_interval_ms(),
        current_frame := 0
    };
set_indicator_state(State, Indicator) ->
    IntervalMs = maps:get(interval_ms, Indicator),
    Interval =
        case IntervalMs > 0 of
            true -> IntervalMs;
            false -> default_interval_ms()
        end,
    State#{
        render_indicator_verbatim := true,
        frames := maps:get(frames, Indicator),
        interval_ms := Interval,
        current_frame := 0
    }.

restart_animation(Component) ->
    pi_component:stop_interval(Component),
    State = pi_component:state(Component),
    case maps:get(frames, State) of
        [_, _ | _] ->
            pi_component:update(
                Component,
                fun(S) -> S#{animation_running := true} end
            ),
            pi_component:start_interval(
                Component, maps:get(interval_ms, State)
            );
        _ ->
            ok
    end.

update_display(State) ->
    RenderedFrame = get_rendered_indicator(State),
    Indicator =
        case RenderedFrame of
            <<>> -> <<>>;
            _ -> <<RenderedFrame/binary, " ">>
        end,
    MessageFn = maps:get(message_color_fn, State),
    pi_text:set_text_state(
        drop_cache(State),
        <<Indicator/binary, (MessageFn(maps:get(message, State)))/binary>>
    ).

get_rendered_indicator(State) ->
    Frames = maps:get(frames, State),
    Frame = nth_or_empty(Frames, maps:get(current_frame, State)),
    case maps:get(render_indicator_verbatim, State) of
        true -> Frame;
        false -> (maps:get(spinner_color_fn, State))(Frame)
    end.

drop_cache(State) ->
    State#{cached_text := nil, cached_width := nil, cached_lines := nil}.

nth_or_empty(_List, N) when N < 0 ->
    <<>>;
nth_or_empty([], _N) ->
    <<>>;
nth_or_empty([H | _], 0) ->
    H;
nth_or_empty([_ | T], N) ->
    nth_or_empty(T, N - 1).

fetch(Key, Opts) ->
    case lists:keyfind(Key, 1, Opts) of
        {Key, Value} -> Value;
        false -> erlang:error({missing_option, Key})
    end.

opt(Key, Opts, Default) ->
    case lists:keyfind(Key, 1, Opts) of
        {Key, Value} -> Value;
        false -> Default
    end.
