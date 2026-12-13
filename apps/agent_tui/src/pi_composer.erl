-module(pi_composer).

-export([init/1, new/1, new/2, set_child/2, set_footer/3, render/3]).

-spec init([{atom(), term()}]) -> map().
-spec new(pi_tui:tui()) -> pi_component:component().
-spec new(pi_tui:tui(), [{atom(), term()}]) -> pi_component:component().
-spec set_child(pi_component:component(), pi_component:component() | nil) -> ok.
-spec set_footer(
    pi_component:component(),
    fun((pi_env:env()) -> binary()),
    fun((pi_env:env()) -> binary())
) -> ok.
-spec render(map(), integer(), pi_env:env()) -> {[binary()], map()}.

new(Tui) ->
    new(Tui, []).

init(Opts) ->
    #{
        child => opt(child, Opts, nil),
        footer_left => opt(footer_left, Opts, fun(_Env) -> <<>> end),
        footer_right => opt(footer_right, Opts, fun(_Env) -> <<>> end),
        padding_x => opt(padding_x, Opts, 1),
        padding_right => opt(padding_right, Opts, 0),
        padding_y => opt(padding_y, Opts, 0),
        footer_gap => opt(footer_gap, Opts, 0),
        margin_bottom => opt(margin_bottom, Opts, 0),
        margin_style => opt(margin_style, Opts, pi_theme:default_style()),
        margin_x => opt(margin_x, Opts, 0)
    }.

new(Tui, Opts) ->
    pi_tui:register(Tui, ?MODULE, Opts).

set_child(Component, Child) ->
    pi_component:update(Component, fun(State) -> State#{child := Child} end).

set_footer(Component, Left, Right) ->
    pi_component:update(
        Component,
        fun(State) -> State#{footer_left := Left, footer_right := Right} end
    ).

render(State, Width0, Env) ->
    Width = max(1, Width0),
    Margin = min(maps:get(margin_x, State), max(0, (Width - 1) div 2)),
    PanelWidth = max(1, Width - Margin * 2),
    PaddingX = maps:get(padding_x, State),
    PaddingRight = maps:get(padding_right, State),
    Trailing = PaddingX + PaddingRight,
    InnerWidth = max(1, PanelWidth - PaddingX * 2 - Trailing - 2),
    Pad = binary:copy(<<" ">>, PaddingX),
    RightPad = binary:copy(<<" ">>, PaddingRight),
    ChildLines =
        case maps:get(child, State) of
            nil -> [<<>>];
            Child -> pi_env:render_component(Env, Child, InnerWidth)
        end,
    Content = [
        render_content_line(Line, I, Pad, RightPad, InnerWidth)
     || {Line, I} <- index(ChildLines)
    ],
    FooterWidth = max(1, PanelWidth - PaddingX - 2 - PaddingRight),
    Footer =
        <<Pad/binary, "  ", (footer_text(State, Env, FooterWidth))/binary>>,
    BlankRow = binary:copy(<<" ">>, PanelWidth),
    Blank = lists:duplicate(maps:get(padding_y, State), BlankRow),
    FooterBlank = lists:duplicate(maps:get(footer_gap, State), BlankRow),
    Left = binary:copy(<<" ">>, Margin),
    Rows = Blank ++ Content ++ FooterBlank ++ [Footer] ++ Blank,
    BlockRows = [paint_composer_row(Row, Left, PanelWidth) || Row <- Rows],
    MarginRows =
        lists:duplicate(
            maps:get(margin_bottom, State),
            <<Left/binary,
                (pi_theme:paint_line(
                    maps:get(margin_style, State), PanelWidth, BlankRow
                ))/binary,
                Left/binary>>
        ),
    {BlockRows ++ MarginRows, State}.

footer_text(State, Env, Width) ->
    Right = fit((maps:get(footer_right, State))(Env), Width),
    RightWidth = pi_utils:visible_width(Right),
    LeftWidth0 =
        max(
            0,
            Width - RightWidth -
                (case RightWidth > 0 of
                    true -> 1;
                    false -> 0
                end)
        ),
    Left = fit((maps:get(footer_left, State))(Env), LeftWidth0),
    LeftWidth = pi_utils:visible_width(Left),
    Gap = max(0, Width - LeftWidth - RightWidth),
    <<Left/binary, (binary:copy(<<" ">>, Gap))/binary, Right/binary>>.

fit(Line, Width) ->
    case pi_utils:visible_width(Line) =< Width of
        true ->
            Line;
        false ->
            pi_truncate:truncate_to_width(Line, Width, [
                {ellipsis, <<16#2026/utf8>>}
            ])
    end.

index(List) ->
    index(List, 0, []).

index([], _I, Acc) ->
    lists:reverse(Acc);
index([H | T], I, Acc) ->
    index(T, I + 1, [{H, I} | Acc]).

opt(Key, Opts, Default) ->
    case lists:keyfind(Key, 1, Opts) of
        {Key, Value} -> Value;
        false -> Default
    end.

render_content_line(Line, I, Pad, RightPad, InnerWidth) ->
    Prompt =
        case I of
            0 -> pi_theme:accent(<<16#276F/utf8>>);
            _ -> <<" ">>
        end,
    Text = fit(Line, InnerWidth),
    Padding = binary:copy(
        <<" ">>, max(0, InnerWidth - pi_utils:visible_width(Text))
    ),
    <<Pad/binary, Prompt/binary, " ", Pad/binary, Text/binary, Padding/binary,
        Pad/binary, RightPad/binary>>.

paint_composer_row(Row, Left, PanelWidth) ->
    Painted = pi_theme:paint_line(pi_theme:panel_style(), PanelWidth, Row),
    <<Left/binary, Painted/binary, Left/binary>>.
