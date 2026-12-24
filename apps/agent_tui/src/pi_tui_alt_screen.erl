-module(pi_tui_alt_screen).

-include("pi_tui.hrl").

-export([
    page_scroll_overlap/0,
    mouse_wheel_lines/0,
    parse_sgr_mouse/1,
    parse_legacy_mouse/1,
    parse_mouse/1,
    start_link/1, start_link/2,
    set_layout_tree/2,
    set_default_style/2,
    set_scroll_keys_enabled/2,
    get_primary_scroll_view/1,
    scroll_by/2,
    scroll_to_top/1,
    scroll_to_bottom/1,
    handle_msg/2,
    before_terminal_start/1,
    before_terminal_stop/1,
    after_terminal_start/1,
    after_terminal_stop/1,
    handle_input/2,
    do_render/1
]).

-export_type([module_msg/0]).

-spec page_scroll_overlap() -> non_neg_integer().
-spec mouse_wheel_lines() -> pos_integer().
-spec parse_sgr_mouse(binary()) -> {integer(), boolean()} | nil.
-spec parse_legacy_mouse(binary()) -> {integer(), boolean()} | nil.
-spec parse_mouse(binary()) -> {integer(), boolean()} | nil.
-spec start_link(pid()) -> {ok, pid()} | {error, term()} | ignore.
-spec start_link(pid(), [{atom(), term()}]) ->
    {ok, pid()} | {error, term()} | ignore.
-type module_msg() ::
    {set_layout_tree, pi_layout:layout_node()}
    | {set_default_style, binary() | nil}
    | {set_scroll_keys_enabled, boolean()}
    | get_primary_scroll_view
    | {scroll_by, integer()}
    | scroll_to_top
    | scroll_to_bottom.

-spec set_layout_tree(pi_tui:tui(), pi_layout:layout_node()) -> ok.
-spec set_default_style(pi_tui:tui(), binary() | nil) -> ok.
-spec set_scroll_keys_enabled(pi_tui:tui(), boolean()) -> ok.
-spec get_primary_scroll_view(pi_tui:tui()) -> pi_component:component() | nil.
-spec scroll_by(pi_tui:tui(), integer()) -> ok.
-spec scroll_to_top(pi_tui:tui()) -> ok.
-spec scroll_to_bottom(pi_tui:tui()) -> ok.
-spec handle_msg(module_msg(), pi_tui:state()) ->
    {reply, term(), pi_tui:state()}.
-spec before_terminal_start(pi_tui:state()) -> pi_tui:state().
-spec before_terminal_stop(pi_tui:state()) -> pi_tui:state().
-spec after_terminal_start(pi_tui:state()) -> pi_tui:state().
-spec after_terminal_stop(pi_tui:state()) -> pi_tui:state().
-spec handle_input(pi_tui:state(), binary()) -> {boolean(), pi_tui:state()}.
-spec do_render(pi_tui:state()) -> pi_tui:state().

-define(ENTER_ALT, <<"\e[?1049h">>).
-define(EXIT_ALT, <<"\e[?1049l">>).
-define(DISABLE_AUTOWRAP, <<"\e[?7l">>).
-define(ENABLE_AUTOWRAP, <<"\e[?7h">>).
-define(BEGIN_SYNC, <<"\e[?2026h">>).
-define(END_SYNC, <<"\e[?2026l">>).
-define(PAGE_SCROLL_OVERLAP, 4).
-define(ENABLE_MOUSE, <<"\e[?1000h\e[?1006h">>).
-define(DISABLE_MOUSE, <<"\e[?1006l\e[?1000l">>).
-define(MOUSE_WHEEL_LINES, 3).

page_scroll_overlap() -> ?PAGE_SCROLL_OVERLAP.
mouse_wheel_lines() -> ?MOUSE_WHEEL_LINES.

parse_sgr_mouse(Data) ->
    case
        starts_with(Data, <<"\e[<">>) andalso
            (ends_with(Data, <<"M">>) orelse ends_with(Data, <<"m">>)) andalso
            byte_size(Data) >= 6
    of
        false ->
            nil;
        true ->
            Body = binary_part(Data, 3, byte_size(Data) - 4),
            Press = ends_with(Data, <<"M">>),
            case binary:split(Body, <<";">>, [global]) of
                [CB | _] ->
                    case parse_full_int(CB) of
                        {ok, B} -> {B, Press};
                        error -> nil
                    end;
                [] ->
                    nil
            end
    end.

parse_legacy_mouse(Data) ->
    case starts_with(Data, <<"\e[M">>) andalso byte_size(Data) >= 6 of
        true ->
            Button = binary:at(Data, 3) - 32,
            case Button >= 0 of
                true -> {Button, true};
                false -> nil
            end;
        false ->
            nil
    end.

parse_mouse(Data) ->
    case parse_sgr_mouse(Data) of
        nil -> parse_legacy_mouse(Data);
        Report -> Report
    end.

start_link(Terminal) ->
    start_link(Terminal, []).

start_link(Terminal, Opts) ->
    Merged = [{module, ?MODULE} | [P || P <- Opts, element(1, P) =/= module]],
    pi_tui:start_link(Terminal, Merged).

set_layout_tree(Tui, Tree) ->
    gen_server:call(Tui, {module_call, {set_layout_tree, Tree}}).

set_default_style(Tui, Style) ->
    gen_server:call(Tui, {module_call, {set_default_style, Style}}).

set_scroll_keys_enabled(Tui, Enabled) ->
    gen_server:call(Tui, {module_call, {set_scroll_keys_enabled, Enabled}}).

get_primary_scroll_view(Tui) ->
    gen_server:call(Tui, {module_call, get_primary_scroll_view}).

scroll_by(Tui, Lines) ->
    gen_server:call(Tui, {module_call, {scroll_by, Lines}}).

scroll_to_top(Tui) ->
    gen_server:call(Tui, {module_call, scroll_to_top}).

scroll_to_bottom(Tui) ->
    gen_server:call(Tui, {module_call, scroll_to_bottom}).

handle_msg({set_layout_tree, Tree}, S) ->
    {reply, ok,
        request_render(S#state{layout_tree = Tree, previous_screen = []})};
handle_msg({set_default_style, Style}, S) ->
    {reply, ok,
        request_render(S#state{default_style = Style, previous_screen = []})};
handle_msg({set_scroll_keys_enabled, Enabled}, S) ->
    {reply, ok, S#state{scroll_keys_enabled = Enabled}};
handle_msg(get_primary_scroll_view, S) ->
    {reply, S#state.primary_scroll_view, S};
handle_msg({scroll_by, Lines}, S) ->
    {Changed, S1} = scroll_primary(S, fun(St) ->
        element(1, pi_scroll_view:scroll_by_state(St, Lines))
    end),
    {reply, ok,
        case Changed of
            true -> request_render(S1);
            false -> S1
        end};
handle_msg(scroll_to_top, S) ->
    {Changed, S1} = scroll_primary(
        S, fun pi_scroll_view:scroll_to_start_state/1
    ),
    {reply, ok,
        case Changed of
            true -> request_render(S1);
            false -> S1
        end};
handle_msg(scroll_to_bottom, S) ->
    {Changed, S1} = scroll_primary(S, fun pi_scroll_view:scroll_to_end_state/1),
    {reply, ok,
        case Changed of
            true -> request_render(S1);
            false -> S1
        end}.

before_terminal_start(S) ->
    pi_terminal:write(
        S#state.terminal,
        <<?ENTER_ALT/binary, ?DISABLE_AUTOWRAP/binary, ?ENABLE_MOUSE/binary,
            "\e[2J\e[H\e[?25l">>
    ),
    S#state{
        alt_screen_active = true,
        previous_screen = [],
        previous_width = 0,
        previous_height = 0
    }.

before_terminal_stop(S) -> S.
after_terminal_start(S) -> S.

after_terminal_stop(S) ->
    case S#state.alt_screen_active of
        true ->
            pi_terminal:write(
                S#state.terminal,
                <<?BEGIN_SYNC/binary, ?EXIT_ALT/binary, ?DISABLE_MOUSE/binary,
                    ?ENABLE_AUTOWRAP/binary, "\e[?25h", ?END_SYNC/binary>>
            ),
            S#state{alt_screen_active = false};
        false ->
            S
    end.

handle_input(S, Data) ->
    case parse_mouse(Data) of
        {64, true} ->
            {true, scroll_if_enabled(S, -?MOUSE_WHEEL_LINES)};
        {65, true} ->
            {true, scroll_if_enabled(S, ?MOUSE_WHEEL_LINES)};
        {_Button, _Press} ->
            {true, S};
        nil ->
            case S#state.scroll_keys_enabled of
                false ->
                    {false, S};
                true ->
                    case scroll_key(S, Data) of
                        nil -> {false, S};
                        {Fun, S1} -> {true, Fun(S1)}
                    end
            end
    end.

do_render(S) ->
    case S#state.stopped orelse not S#state.alt_screen_active of
        true ->
            S;
        false ->
            pi_env:clear_updates(),
            S1 = do_render_frame(S),
            pi_tui:flush_render_updates(S1)
    end.

do_render_frame(S0) ->
    S = S0#state{last_render_ns = erlang:monotonic_time()},
    case S#state.layout_tree of
        nil ->
            S;
        Tree ->
            Terminal = S#state.terminal,
            Width = max(1, pi_terminal:columns(Terminal)),
            Height = max(1, pi_terminal:rows(Terminal)),
            Env = pi_tui:make_env(S),
            Frame = pi_layout:render_layout_frame(Tree, Width, Height, Env),
            S1 = S#state{
                primary_scroll_view = maps:get(primary_scroll_view, Frame)
            },
            Screen0 = pi_tui:resolve_fake_cursors(
                maps:get(lines, Frame), S1#state.show_hardware_cursor
            ),
            {CursorPos, Screen1} = pi_tui:extract_cursor_position(
                Screen0, Height
            ),
            Screen2 = pi_tui:apply_line_resets(Screen1),
            Screen3 =
                [
                    case pi_utils:visible_width(Line) =< Width of
                        true -> Line;
                        false -> pi_utils:slice_by_column(Line, 0, Width, true)
                    end
                 || Line <- Screen2
                ],
            Screen =
                case S1#state.default_style of
                    nil ->
                        Screen3;
                    Style ->
                        [
                            pi_theme:paint_line(Style, Width, Line)
                         || Line <- Screen3
                        ]
                end,
            FullRedraw =
                S1#state.previous_screen =:= [] orelse
                    S1#state.previous_width =/= Width orelse
                    S1#state.previous_height =/= Height,
            S2 =
                case FullRedraw of
                    true ->
                        S1#state{
                            full_redraw_count =
                                S1#state.full_redraw_count +
                                    1
                        };
                    false ->
                        S1
                end,
            Buf0 = [?BEGIN_SYNC],
            Buf1 =
                case FullRedraw of
                    true -> [<<"\e[2J">> | Buf0];
                    false -> Buf0
                end,
            ScreenTuple = list_to_tuple(Screen),
            PrevTuple = list_to_tuple(S2#state.previous_screen),
            Buf2 = render_rows(
                0, Height, ScreenTuple, PrevTuple, FullRedraw, Buf1
            ),
            Buf3 =
                case CursorPos of
                    nil ->
                        [<<"\e[?25l">> | Buf2];
                    {CursorRow, CursorCol} ->
                        Visibility =
                            case S2#state.show_hardware_cursor of
                                true -> <<"\e[?25h">>;
                                false -> <<"\e[?25l">>
                            end,
                        [
                            <<
                                (row_col_seq(CursorRow, min(Width, CursorCol)))/binary,
                                Visibility/binary
                            >>
                            | Buf2
                        ]
                end,
            Data = iolist_to_binary(lists:reverse([?END_SYNC | Buf3])),
            pi_terminal:write(Terminal, Data),
            S2#state{
                previous_screen = Screen,
                previous_width = Width,
                previous_height = Height
            }
    end.

render_rows(Row, Height, _ScreenTuple, _PrevTuple, _FullRedraw, Buf) when
    Row >= Height
->
    Buf;
render_rows(Row, Height, ScreenTuple, PrevTuple, FullRedraw, Buf) ->
    Line = element(Row + 1, ScreenTuple),
    OldLine =
        case Row < tuple_size(PrevTuple) of
            true -> element(Row + 1, PrevTuple);
            false -> <<>>
        end,
    Buf1 =
        case FullRedraw orelse Line =/= OldLine of
            true ->
                [
                    [
                        <<"\e[", (integer_to_binary(Row + 1))/binary,
                            ";1H\e[2K">>,
                        Line
                    ]
                    | Buf
                ];
            false ->
                Buf
        end,
    render_rows(Row + 1, Height, ScreenTuple, PrevTuple, FullRedraw, Buf1).

row_col_seq(Row, Col) ->
    <<"\e[", (integer_to_binary(Row + 1))/binary, ";",
        (integer_to_binary(Col + 1))/binary, "H">>.

request_render(S) ->
    erlang:send(self(), request_render),
    S.

scroll_if_enabled(S, Lines) ->
    case S#state.scroll_keys_enabled of
        true ->
            {Changed, S1} = scroll_primary(S, fun(St) ->
                element(1, pi_scroll_view:scroll_by_state(St, Lines))
            end),
            case Changed of
                true -> request_render(S1);
                false -> S1
            end;
        false ->
            S
    end.

scroll_key(S, Data) ->
    case pi_keybindings:matches(Data, <<"tui.altScreen.pageUp">>) of
        true ->
            {scroll_fun(-page_amount(S)), S};
        false ->
            case pi_keybindings:matches(Data, <<"tui.altScreen.pageDown">>) of
                true ->
                    {scroll_fun(page_amount(S)), S};
                false ->
                    case
                        pi_keybindings:matches(Data, <<"tui.altScreen.top">>)
                    of
                        true ->
                            {fun(S1) -> scroll_top_fun(S1, top) end, S};
                        false ->
                            case
                                pi_keybindings:matches(
                                    Data, <<"tui.altScreen.bottom">>
                                )
                            of
                                true ->
                                    {
                                        fun(S1) ->
                                            scroll_top_fun(S1, bottom)
                                        end,
                                        S
                                    };
                                false ->
                                    nil
                            end
                    end
            end
    end.

scroll_fun(Lines) ->
    fun(S) ->
        {Changed, S1} = scroll_primary(S, fun(St) ->
            element(1, pi_scroll_view:scroll_by_state(St, Lines))
        end),
        case Changed of
            true -> request_render(S1);
            false -> S1
        end
    end.

scroll_top_fun(S, Which) ->
    Fun =
        case Which of
            top -> fun pi_scroll_view:scroll_to_start_state/1;
            bottom -> fun pi_scroll_view:scroll_to_end_state/1
        end,
    {Changed, S1} = scroll_primary(S, Fun),
    case Changed of
        true -> request_render(S1);
        false -> S1
    end.

page_amount(S) ->
    case primary_scroll_state(S) of
        {_Id, _Module, SV} ->
            max(1, maps:get(viewport_height, SV) - ?PAGE_SCROLL_OVERLAP);
        nil ->
            1
    end.

scroll_primary(S, Fun) ->
    case primary_scroll_state(S) of
        nil ->
            {false, S};
        {Id, Module, SV} ->
            Next = Fun(SV),
            Changed = maps:get(scroll_top, Next) =/= maps:get(scroll_top, SV),
            {Changed, S#state{
                components = maps:put(
                    Id, {Module, Next}, S#state.components
                )
            }}
    end.

primary_scroll_state(S) ->
    case S#state.primary_scroll_view of
        #{id := Id} ->
            case maps:find(Id, S#state.components) of
                {ok, {Module, SV}} -> {Id, Module, SV};
                error -> nil
            end;
        _ ->
            nil
    end.

starts_with(Bin, Prefix) ->
    byte_size(Bin) >= byte_size(Prefix) andalso
        binary_part(Bin, 0, byte_size(Prefix)) =:= Prefix.

ends_with(Bin, Suffix) ->
    BinSize = byte_size(Bin),
    SuffixSize = byte_size(Suffix),
    BinSize >= SuffixSize andalso
        binary_part(Bin, BinSize - SuffixSize, SuffixSize) =:= Suffix.

parse_full_int(Bin) ->
    try
        {ok, binary_to_integer(Bin)}
    catch
        _:_ -> error
    end.
