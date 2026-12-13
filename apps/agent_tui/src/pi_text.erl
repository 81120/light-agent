-module(pi_text).

-export([
    init/1,
    new/2,
    set_text/2,
    set_text_state/2,
    set_custom_bg_fn/2,
    set_padding_x/2,
    invalidate/1,
    invalidate_state/1,
    render/3,
    render_impl/2
]).

-spec init([{atom(), term()}]) -> map().
-spec new(pi_tui:tui(), [{atom(), term()}]) -> pi_component:component().
-spec set_text(pi_component:component(), binary()) -> ok.
-spec set_text_state(map(), binary()) -> map().
-spec set_custom_bg_fn(
    pi_component:component(),
    fun((binary()) -> binary()) | nil
) -> ok.
-spec set_padding_x(pi_component:component(), integer()) -> ok.
-spec invalidate(pi_component:component()) -> ok.
-spec invalidate_state(map()) -> map().
-spec render(map(), integer(), pi_env:env()) -> {[binary()], map()}.
-spec render_impl(map(), integer()) -> {[binary()], map()}.

init(Opts) ->
    #{
        text => opt(text_value, Opts, <<>>),
        padding_x => opt(padding_x, Opts, 1),
        padding_y => opt(padding_y, Opts, 1),
        bg_fn => opt(bg_fn, Opts, nil),
        cached_text => nil,
        cached_width => nil,
        cached_lines => nil
    }.

new(Tui, Opts) ->
    pi_tui:register(Tui, ?MODULE, Opts).

set_text(Component, NewText) ->
    pi_component:update(
        Component,
        fun(State) -> set_text_state(State, NewText) end
    ).

set_text_state(State, NewText) ->
    case maps:get(text, State) =:= NewText of
        true -> State;
        false -> drop_cache(State#{text := NewText})
    end.

set_custom_bg_fn(Component, BgFn) ->
    pi_component:update(
        Component,
        fun(State) -> drop_cache(State#{bg_fn := BgFn}) end
    ).

set_padding_x(Component, N) ->
    pi_component:update(
        Component,
        fun(State) -> invalidate_state(State#{padding_x := N}) end
    ).

invalidate(Component) ->
    pi_component:update(Component, fun invalidate_state/1).

invalidate_state(State) ->
    drop_cache(State).

render(State, Width, _Env) ->
    render_impl(State, Width).

render_impl(State, Width) ->
    CacheHit =
        maps:get(cached_lines, State) =/= nil andalso
            maps:get(cached_lines, State) =/= [] andalso
            maps:get(cached_text, State) =:= maps:get(text, State) andalso
            maps:get(cached_width, State) =:= Width,
    Text = maps:get(text, State),
    case true of
        _ when CacheHit ->
            {maps:get(cached_lines, State), State};
        _ ->
            case string:trim(Text) of
                <<>> ->
                    {[], State#{
                        cached_text := Text,
                        cached_width := Width,
                        cached_lines := []
                    }};
                _ ->
                    render_lines(State, Width, Text)
            end
    end.

render_lines(State, Width, Text) ->
    Normalized = binary:replace(Text, <<"\t">>, <<"   ">>, [global]),
    PaddingX = min(maps:get(padding_x, State), max(0, (Width - 1) div 2)),
    ContentWidth = max(1, Width - PaddingX * 2),
    WrappedLines = pi_wrap:wrap_text_with_ansi(Normalized, ContentWidth),
    Margin = binary:copy(<<" ">>, PaddingX),
    BgFn = maps:get(bg_fn, State),
    ContentLines = [
        content_line(Line, Margin, BgFn, Width)
     || Line <- WrappedLines
    ],
    EmptyLine = binary:copy(<<" ">>, Width),
    EmptyLineFinal =
        case BgFn of
            nil -> EmptyLine;
            _ -> pi_utils:apply_background_to_line(EmptyLine, Width, BgFn)
        end,
    EmptyLines = lists:duplicate(maps:get(padding_y, State), EmptyLineFinal),
    Result = EmptyLines ++ ContentLines ++ EmptyLines,
    State1 = State#{
        cached_text := Text,
        cached_width := Width,
        cached_lines := Result
    },
    case Result of
        [] -> {[<<>>], State1};
        _ -> {Result, State1}
    end.

drop_cache(State) ->
    State#{cached_text := nil, cached_width := nil, cached_lines := nil}.

opt(Key, Opts, Default) ->
    case lists:keyfind(Key, 1, Opts) of
        {Key, Value} -> Value;
        false -> Default
    end.

content_line(Line, Margin, BgFn, Width) ->
    WithMargins = <<Margin/binary, Line/binary, Margin/binary>>,
    case BgFn of
        nil ->
            VisibleLen = pi_utils:visible_width(WithMargins),
            <<WithMargins/binary,
                (binary:copy(<<" ">>, max(0, Width - VisibleLen)))/binary>>;
        _ ->
            pi_utils:apply_background_to_line(WithMargins, Width, BgFn)
    end.
