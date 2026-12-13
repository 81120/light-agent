-module(pi_message_panel).

-export([init/1, new/1, new/2, set_child/2, render/3]).

-spec init([{atom(), term()}]) -> map().
-spec new(pi_tui:tui()) -> pi_component:component().
-spec new(pi_tui:tui(), [{atom(), term()}]) -> pi_component:component().
-spec set_child(pi_component:component(), pi_component:component() | nil) -> ok.
-spec render(map(), integer(), pi_env:env()) -> {[binary()], map()}.

new(Tui) ->
    new(Tui, []).

init(Opts) ->
    #{
        child => opt(child, Opts, nil),
        rail_color => opt(rail_color, Opts, pi_theme:accent_color()),
        background => opt(background, Opts, pi_theme:panel_bg_color()),
        gap_style => opt(gap_style, Opts, pi_theme:default_style()),
        padding_x => opt(padding_x, Opts, 2),
        padding_y => opt(padding_y, Opts, 1),
        margin_bottom => opt(margin_bottom, Opts, 1)
    }.

new(Tui, Opts) ->
    pi_tui:register(Tui, ?MODULE, Opts).

set_child(Component, Child) ->
    pi_component:update(Component, fun(State) -> State#{child := Child} end).

render(State, Width0, Env) ->
    Width = max(2, Width0),
    BodyWidth = Width - 1,
    PaddingX = maps:get(padding_x, State),
    PaddingY = maps:get(padding_y, State),
    InnerWidth = max(1, BodyWidth - PaddingX * 2),
    ChildLines =
        case maps:get(child, State) of
            nil -> [<<>>];
            Child -> pi_env:render_component(Env, Child, InnerWidth)
        end,
    Blanks = lists:duplicate(PaddingY, <<>>),
    Lines = Blanks ++ ChildLines ++ Blanks,
    Rail = pi_theme:fg(
        maps:get(rail_color, State),
        pi_theme:bg(maps:get(background, State), <<16#258C/utf8>>)
    ),
    Pad = binary:copy(<<" ">>, PaddingX),
    BodyStyle = <<
        (pi_theme:default_fg())/binary,
        (pi_theme:bg_code(maps:get(background, State)))/binary
    >>,
    BodyLines =
        [
            <<Rail/binary,
                (pi_theme:paint_line(
                    BodyStyle,
                    BodyWidth,
                    <<Pad/binary, (fit(Text, InnerWidth))/binary>>
                ))/binary>>
         || Text <- Lines
        ],
    Gap = lists:duplicate(
        maps:get(margin_bottom, State),
        pi_theme:paint_line(maps:get(gap_style, State), Width, <<>>)
    ),
    {BodyLines ++ Gap, State}.

fit(Line, Width) ->
    case pi_utils:visible_width(Line) =< Width of
        true ->
            Line;
        false ->
            pi_truncate:truncate_to_width(Line, Width, [
                {ellipsis, <<16#2026/utf8>>}
            ])
    end.

opt(Key, Opts, Default) ->
    case lists:keyfind(Key, 1, Opts) of
        {Key, Value} -> Value;
        false -> Default
    end.
