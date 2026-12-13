-module(pi_theme).

-export([
    fg_code/1,
    bg_code/1,
    default_fg_color/0,
    default_bg_color/0,
    panel_bg_color/0,
    panel_alt_bg_color/0,
    dim_color/0,
    border_color/0,
    accent_color/0,
    pink_color/0,
    green_color/0,
    red_color/0,
    yellow_color/0,
    blue_color/0,
    fg/2,
    bg/2,
    bold/1,
    dim/1,
    border/1,
    accent/1,
    pink/1,
    green/1,
    red/1,
    yellow/1,
    blue/1,
    default_fg/0,
    default_bg/0,
    default_style/0,
    panel_style/0,
    panel_alt_style/0,
    reapply_style/2,
    paint_line/3
]).

-export_type([color/0]).

-type color() :: #{r := 0..255, g := 0..255, b := 0..255}.

-spec fg_code(color()) -> binary().
-spec bg_code(color()) -> binary().
-spec default_fg_color() -> color().
-spec default_bg_color() -> color().
-spec panel_bg_color() -> color().
-spec panel_alt_bg_color() -> color().
-spec dim_color() -> color().
-spec border_color() -> color().
-spec accent_color() -> color().
-spec pink_color() -> color().
-spec green_color() -> color().
-spec red_color() -> color().
-spec yellow_color() -> color().
-spec blue_color() -> color().
-spec fg(color(), binary()) -> binary().
-spec bg(color(), binary()) -> binary().
-spec bold(binary()) -> binary().
-spec dim(binary()) -> binary().
-spec border(binary()) -> binary().
-spec accent(binary()) -> binary().
-spec pink(binary()) -> binary().
-spec green(binary()) -> binary().
-spec red(binary()) -> binary().
-spec yellow(binary()) -> binary().
-spec blue(binary()) -> binary().
-spec default_fg() -> binary().
-spec default_bg() -> binary().
-spec default_style() -> binary().
-spec panel_style() -> binary().
-spec panel_alt_style() -> binary().
-spec reapply_style(binary(), binary()) -> binary().
-spec paint_line(binary(), non_neg_integer(), binary()) -> binary().

fg_code(#{r := R, g := G, b := B}) ->
    <<"\e[38;2;", (integer_to_binary(R))/binary, ";",
        (integer_to_binary(G))/binary, ";", (integer_to_binary(B))/binary,
        "m">>.

bg_code(#{r := R, g := G, b := B}) ->
    <<"\e[48;2;", (integer_to_binary(R))/binary, ";",
        (integer_to_binary(G))/binary, ";", (integer_to_binary(B))/binary,
        "m">>.

default_fg_color() -> color(192, 202, 245).
default_bg_color() -> color(26, 27, 38).
panel_bg_color() -> color(36, 40, 59).
panel_alt_bg_color() -> color(31, 35, 53).
dim_color() -> color(115, 122, 162).
border_color() -> color(59, 66, 97).
accent_color() -> color(255, 175, 135).
pink_color() -> color(215, 95, 135).
green_color() -> color(158, 206, 106).
red_color() -> color(219, 75, 75).
yellow_color() -> color(224, 175, 104).
blue_color() -> color(122, 162, 247).

fg(Color, S) ->
    <<(fg_code(Color))/binary, S/binary, "\e[39m">>.

bg(Color, S) ->
    <<(bg_code(Color))/binary, S/binary, "\e[49m">>.

bold(S) ->
    <<"\e[1m", S/binary, "\e[22m">>.

dim(S) -> fg(dim_color(), S).
border(S) -> fg(border_color(), S).
accent(S) -> fg(accent_color(), S).
pink(S) -> fg(pink_color(), S).
green(S) -> fg(green_color(), S).
red(S) -> fg(red_color(), S).
yellow(S) -> fg(yellow_color(), S).
blue(S) -> fg(blue_color(), S).

default_fg() -> fg_code(default_fg_color()).
default_bg() -> bg_code(default_bg_color()).
default_style() -> <<(default_fg())/binary, (default_bg())/binary>>.
panel_style() -> <<(default_fg())/binary, (bg_code(panel_bg_color()))/binary>>.
panel_alt_style() ->
    <<(default_fg())/binary, (bg_code(panel_alt_bg_color()))/binary>>.

reapply_style(Style, S0) ->
    S1 = binary:replace(S0, <<"\e[0m">>, <<"\e[0m", Style/binary>>, [global]),
    S2 = binary:replace(S1, <<"\e[39m">>, <<"\e[39m", Style/binary>>, [global]),
    binary:replace(S2, <<"\e[49m">>, <<"\e[49m", Style/binary>>, [global]).

paint_line(Style, Width, Line) ->
    Padding = max(0, Width - pi_utils:visible_width(Line)),
    Padded = <<Line/binary, (binary:copy(<<" ">>, Padding))/binary>>,
    <<Style/binary, (reapply_style(Style, Padded))/binary, "\e[0m">>.

color(R, G, B) ->
    #{r => R, g => G, b => B}.
