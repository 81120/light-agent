-module(pi_layout).

-export([
    default_opts/0,
    opts/1,
    intersect_rect/2,
    clamp_size/2,
    allocate_stack_sizes/4,
    measure_height/3,
    translate_box/2,
    update_clips/2,
    layout_tree/8,
    composite_line/5,
    paint_box/3,
    render_layout_frame/4
]).

-export_type([rect/0, opts/0, layout_node/0, box/0, frame/0]).

-type rect() :: #{
    x := integer(),
    y := integer(),
    width := non_neg_integer(),
    height := non_neg_integer()
}.
-type opts() :: #{
    basis := non_neg_integer() | nil,
    grow := non_neg_integer(),
    shrink := non_neg_integer(),
    min := non_neg_integer(),
    max := non_neg_integer(),
    visible := fun((pi_env:env()) -> boolean()) | nil,
    bg := binary() | nil
}.
-type layout_node() ::
    {leaf, pi_component:component()}
    | {vstack, integer(), [{layout_node(), opts()}]}
    | {hstack, integer(), [{layout_node(), opts()}]}
    | {scroll, layout_node(), pi_component:component()}.
-type box() :: map().
-type frame() :: #{
    lines := [binary()],
    root := box(),
    primary_scroll_view := pi_component:component() | nil
}.

-spec default_opts() -> opts().
-spec opts([{atom(), term()}]) -> opts().
-spec intersect_rect(rect(), rect()) -> rect().
-spec clamp_size(integer(), opts()) -> non_neg_integer().
-spec allocate_stack_sizes(
    [opts()],
    [integer()],
    non_neg_integer() | nil,
    non_neg_integer()
) -> [non_neg_integer()].
-spec measure_height(layout_node(), integer(), pi_env:env()) ->
    non_neg_integer().
-spec translate_box(box(), integer()) -> box().
-spec update_clips(box(), rect()) -> box().
-spec layout_tree(
    layout_node(),
    integer(),
    integer(),
    integer(),
    integer() | nil,
    rect(),
    binary() | nil,
    pi_env:env()
) ->
    {box(), pi_component:component() | nil}.
-spec composite_line(binary(), binary(), integer(), integer(), integer()) ->
    binary().
-spec paint_box(box(), [binary()], integer()) -> [binary()].
-spec render_layout_frame(layout_node(), integer(), integer(), pi_env:env()) ->
    frame().

-define(INT_MAX, 4611686018427387903).

default_opts() ->
    opts([]).

opts(Opts) ->
    #{
        basis => opt_raw(basis, Opts, nil),
        grow => or_default(opt_raw(grow, Opts, nil), 0),
        shrink => or_default(opt_raw(shrink, Opts, nil), 1),
        min => or_default(opt_raw(min_size, Opts, nil), 0),
        max => or_default(opt_raw(max_size, Opts, nil), ?INT_MAX),
        visible => opt_raw(visible, Opts, nil),
        bg => opt_raw(bg, Opts, nil)
    }.

intersect_rect(A, B) ->
    X = max(maps:get(x, A), maps:get(x, B)),
    Y = max(maps:get(y, A), maps:get(y, B)),
    Right = min(
        maps:get(x, A) + maps:get(width, A), maps:get(x, B) + maps:get(width, B)
    ),
    Bottom = min(
        maps:get(y, A) + maps:get(height, A),
        maps:get(y, B) + maps:get(height, B)
    ),
    #{x => X, y => Y, width => max(0, Right - X), height => max(0, Bottom - Y)}.

clamp_size(Size, O) ->
    max(maps:get(min, O), min(maps:get(max, O), max(0, Size))).

allocate_stack_sizes(Opts, Intrinsic, Available, Gap) ->
    Sizes =
        [
            clamp_size(or_default(maps:get(basis, O), V), O)
         || {O, V} <- lists:zip(Opts, Intrinsic)
        ],
    case Available of
        nil ->
            Sizes;
        _ ->
            GapTotal = max(0, length(Opts) - 1) * Gap,
            Content = max(0, Available - GapTotal),
            Total = lists:sum(Sizes),
            case true of
                _ when Total < Content ->
                    distribute(Sizes, Opts, Content - Total, grow);
                _ when Total > Content ->
                    distribute(Sizes, Opts, Total - Content, shrink);
                _ ->
                    Sizes
            end
    end.

distribute(Sizes, _Opts, Amount, _Mode) when Amount =< 0 ->
    Sizes;
distribute(Sizes, Opts, Amount, Mode) ->
    {Sizes1, Remaining, Distributed} = distribute_pass(
        Sizes, Opts, Amount, Mode
    ),
    case Distributed > 0 andalso Remaining > 0 of
        true -> distribute(Sizes1, Opts, Remaining, Mode);
        false -> Sizes1
    end.

distribute_pass(Sizes, Opts, Amount, Mode) ->
    Candidates =
        [
            I
         || {Size, I} <- index1(Sizes),
            eligible(Mode, lists:nth(I + 1, Opts), Size)
        ],
    case Candidates of
        [] ->
            {Sizes, Amount, 0};
        _ ->
            TotalWeight =
                lists:sum([
                    distribution_weight(
                        Mode, lists:nth(I + 1, Opts), lists:nth(I + 1, Sizes)
                    )
                 || I <- Candidates
                ]),
            case TotalWeight > 0 of
                true ->
                    apply_distribution(
                        Sizes, Opts, Amount, Mode, Candidates, TotalWeight, 0
                    );
                false ->
                    {Sizes, Amount, 0}
            end
    end.

apply_distribution(
    Sizes, _Opts, Remaining, _Mode, [], _TotalWeight, Distributed
) ->
    {Sizes, Remaining, Distributed};
apply_distribution(
    Sizes, Opts, Remaining, Mode, [I | Rest], TotalWeight, Distributed
) ->
    case Remaining > 0 of
        false ->
            apply_distribution(
                Sizes, Opts, Remaining, Mode, Rest, TotalWeight, Distributed
            );
        true ->
            O = lists:nth(I + 1, Opts),
            Size = lists:nth(I + 1, Sizes),
            Weight = distribution_weight(Mode, O, Size),
            Proposed = max(1, (Remaining * Weight) div TotalWeight),
            Capacity = distribution_capacity(Mode, O, Size),
            Delta = min(Remaining, min(Proposed, Capacity)),
            case Delta > 0 of
                true ->
                    NewSize =
                        case Mode of
                            grow -> Size + Delta;
                            shrink -> Size - Delta
                        end,
                    Sizes1 = replace_at(Sizes, I, NewSize),
                    apply_distribution(
                        Sizes1,
                        Opts,
                        Remaining - Delta,
                        Mode,
                        Rest,
                        TotalWeight,
                        Distributed + Delta
                    );
                false ->
                    apply_distribution(
                        Sizes,
                        Opts,
                        Remaining,
                        Mode,
                        Rest,
                        TotalWeight,
                        Distributed
                    )
            end
    end.

eligible(grow, O, Size) ->
    maps:get(grow, O) > 0 andalso Size < maps:get(max, O);
eligible(shrink, O, Size) ->
    maps:get(shrink, O) > 0 andalso Size > maps:get(min, O).

distribution_weight(grow, O, _Size) -> maps:get(grow, O);
distribution_weight(shrink, O, Size) -> maps:get(shrink, O) * max(1, Size).

distribution_capacity(grow, O, Size) -> maps:get(max, O) - Size;
distribution_capacity(shrink, O, Size) -> Size - maps:get(min, O).

visible_entries(Entries, Env) ->
    [
        E
     || E = {_Tree, O} <- Entries,
        case maps:get(visible, O) of
            nil -> true;
            F -> F(Env)
        end
    ].

allocate_hstack_widths(Opts, Available, Gap) ->
    Intrinsic = [or_default(maps:get(basis, O), 0) || O <- Opts],
    allocate_stack_sizes(Opts, Intrinsic, Available, Gap).

measure_height({leaf, Component}, Width, Env) ->
    Lines = pi_env:render_component(Env, Component, max(1, Width)),
    length(Lines);
measure_height({vstack, Gap, Entries}, Width, Env) ->
    Visible = visible_entries(Entries, Env),
    Opts = [O || {_Tree, O} <- Visible],
    Trees = [Tree || {Tree, _O} <- Visible],
    Intrinsic =
        [
            {
                case maps:get(basis, O) of
                    nil -> measure_height(Child, Width, Env);
                    Basis -> Basis
                end,
                O
            }
         || {Child, O} <- lists:zip(Trees, Opts)
        ],
    Sizes = allocate_stack_sizes(Opts, [I || {I, _O} <- Intrinsic], nil, Gap),
    lists:sum(Sizes) + max(0, length(Opts) - 1) * Gap;
measure_height({hstack, Gap, Entries}, Width, Env) ->
    Visible = visible_entries(Entries, Env),
    Opts = [O || {_Tree, O} <- Visible],
    Trees = [Tree || {Tree, _O} <- Visible],
    case Trees of
        [] ->
            0;
        _ ->
            Widths = allocate_hstack_widths(Opts, Width, Gap),
            lists:max([
                measure_height(Child, max(1, W), Env)
             || {W, Child} <- lists:zip(Widths, Trees)
            ])
    end;
measure_height({scroll, Child, _SV}, Width, Env) ->
    measure_height(Child, Width, Env).

translate_box(B, DeltaY) ->
    Rect = maps:get(rect, B),
    Rect1 = Rect#{y := maps:get(y, Rect) + DeltaY},
    B#{
        rect := Rect1,
        children := [
            translate_box(Child, DeltaY)
         || Child <- maps:get(children, B)
        ]
    }.

update_clips(B, ParentClip) ->
    Clip = intersect_rect(maps:get(rect, B), ParentClip),
    B#{
        clip := Clip,
        children := [
            update_clips(Child, Clip)
         || Child <- maps:get(children, B)
        ]
    }.

layout_tree({leaf, Component}, X, Y, Width, Height, Clip, Bg, Env) ->
    SafeWidth = max(1, Width),
    Lines = pi_env:render_component(Env, Component, SafeWidth),
    Allocated =
        case Height of
            nil -> length(Lines);
            H -> max(0, H)
        end,
    LineOffset =
        case length(Lines) > Allocated andalso Allocated > 0 of
            true ->
                case find_cursor_line(Lines) of
                    nil ->
                        0;
                    CursorLine when CursorLine >= Allocated ->
                        CursorLine - Allocated + 1;
                    _ ->
                        0
                end;
            false ->
                0
        end,
    Rect = #{x => X, y => Y, width => SafeWidth, height => Allocated},
    Box = #{
        component => Component,
        rect => Rect,
        clip => intersect_rect(Clip, Rect),
        children => [],
        lines => Lines,
        line_offset => LineOffset,
        scroll_view => nil,
        bg => Bg
    },
    {Box, nil};
layout_tree({vstack, Gap, Entries}, X, Y, Width, Height, Clip, Bg, Env) ->
    SafeWidth = max(1, Width),
    Visible = visible_entries(Entries, Env),
    Opts = [O || {_Tree, O} <- Visible],
    Trees = [Tree || {Tree, _O} <- Visible],
    Intrinsic =
        [
            {
                case maps:get(basis, O) of
                    nil -> measure_height(Child, SafeWidth, Env);
                    Basis -> Basis
                end,
                O
            }
         || {Child, O} <- lists:zip(Trees, Opts)
        ],
    Sizes = allocate_stack_sizes(
        Opts, [I || {I, _O} <- Intrinsic], Height, Gap
    ),
    NaturalHeight = lists:sum(Sizes) + max(0, length(Opts) - 1) * Gap,
    Allocated =
        case Height of
            nil -> NaturalHeight;
            H -> max(0, H)
        end,
    Rect = #{x => X, y => Y, width => SafeWidth, height => Allocated},
    BoxClip = intersect_rect(Clip, Rect),
    {Children, _ChildY, Primary} =
        lists:foldl(
            fun({Size, I}, {Acc, ChildY, Primary0}) ->
                {ChildBox, ChildPrimary} =
                    layout_tree(
                        lists:nth(I + 1, Trees),
                        X,
                        ChildY,
                        SafeWidth,
                        Size,
                        BoxClip,
                        maps:get(bg, lists:nth(I + 1, Opts)),
                        Env
                    ),
                {
                    [ChildBox | Acc],
                    ChildY + Size + Gap,
                    primary_combine(Primary0, ChildPrimary)
                }
            end,
            {[], Y, nil},
            index1(Sizes)
        ),
    Box = #{
        component => nil,
        rect => Rect,
        clip => BoxClip,
        children => lists:reverse(Children),
        lines => nil,
        line_offset => 0,
        scroll_view => nil,
        bg => Bg
    },
    {Box, Primary};
layout_tree({hstack, Gap, Entries}, X, Y, Width, Height, Clip, Bg, Env) ->
    SafeWidth = max(1, Width),
    Visible = visible_entries(Entries, Env),
    Opts = [O || {_Tree, O} <- Visible],
    Trees = [Tree || {Tree, _O} <- Visible],
    Widths = allocate_hstack_widths(Opts, SafeWidth, Gap),
    RectHeight =
        case Height of
            nil -> 0;
            H -> max(0, H)
        end,
    Rect = #{x => X, y => Y, width => SafeWidth, height => RectHeight},
    BoxClip = intersect_rect(Clip, Rect),
    {Children0, _ChildX, Primary} =
        lists:foldl(
            fun({ChildWidth, I}, {Acc, ChildX, Primary0}) ->
                {ChildBox, ChildPrimary} =
                    layout_tree(
                        lists:nth(I + 1, Trees),
                        ChildX,
                        Y,
                        max(0, ChildWidth),
                        Height,
                        BoxClip,
                        maps:get(bg, lists:nth(I + 1, Opts)),
                        Env
                    ),
                {
                    [ChildBox | Acc],
                    ChildX + ChildWidth + Gap,
                    primary_combine(Primary0, ChildPrimary)
                }
            end,
            {[], X, nil},
            index1(Widths)
        ),
    Children = lists:reverse(Children0),
    NaturalHeight =
        case Children of
            [] ->
                0;
            _ ->
                lists:max([maps:get(height, maps:get(rect, C)) || C <- Children])
        end,
    Allocated =
        case Height of
            nil -> NaturalHeight;
            H1 -> max(0, H1)
        end,
    Rect1 = Rect#{height := Allocated},
    BoxClip1 = intersect_rect(Clip, Rect1),
    Children1 = [update_clips(C, BoxClip1) || C <- Children],
    Box = #{
        component => nil,
        rect => Rect1,
        clip => BoxClip1,
        children => Children1,
        lines => nil,
        line_offset => 0,
        scroll_view => nil,
        bg => Bg
    },
    {Box, Primary};
layout_tree({scroll, Child, SV}, X, Y, Width, Height, Clip, Bg, Env) ->
    SafeWidth = max(1, Width),
    State = pi_env:component_state(Env, SV),
    PreviousScrollTop = maps:get(scroll_top, State),
    {ChildBox0, ChildPrimary} =
        layout_tree(
            Child, X, Y - PreviousScrollTop, SafeWidth, nil, Clip, nil, Env
        ),
    ContentHeight = maps:get(height, maps:get(rect, ChildBox0)),
    ViewportHeight =
        case Height of
            nil -> ContentHeight;
            H -> max(0, H)
        end,
    State1 = pi_scroll_view:update_layout_state(
        State, ContentHeight, ViewportHeight
    ),
    pi_env:update_component(Env, SV, fun(_Old) -> State1 end),
    ChildBox1 = translate_box(
        ChildBox0, PreviousScrollTop - maps:get(scroll_top, State1)
    ),
    Primary = primary_combine(ChildPrimary, SV),
    Rect = #{x => X, y => Y, width => SafeWidth, height => ViewportHeight},
    ChildClip = intersect_rect(Clip, Rect),
    ChildBox = update_clips(ChildBox1, ChildClip),
    Box = #{
        component => nil,
        rect => Rect,
        clip => ChildClip,
        children => [ChildBox],
        lines => nil,
        line_offset => 0,
        scroll_view => SV,
        bg => Bg
    },
    {Box, Primary}.

find_cursor_line(Lines) ->
    Marker = pi_tui:cursor_marker(),
    find_cursor_line_loop(Lines, 0, length(Lines), Marker).

find_cursor_line_loop(_Lines, I, N, _Marker) when I >= N ->
    nil;
find_cursor_line_loop(Lines, I, N, Marker) ->
    Line = lists:nth(I + 1, Lines),
    case binary:match(Line, Marker) of
        nomatch -> find_cursor_line_loop(Lines, I + 1, N, Marker);
        _ -> I
    end.

composite_line(Base, Overlay, StartCol, OverlayWidth, TotalWidth) ->
    {OverlayText, OverlayW} = pi_utils:slice_with_width(
        Overlay, 0, OverlayWidth, true
    ),
    BeforeText = pi_utils:slice_by_column(Base, 0, StartCol, true),
    AfterCol = StartCol + OverlayWidth,
    AfterText =
        case AfterCol < TotalWidth of
            true ->
                pi_utils:slice_by_column(
                    Base, AfterCol, TotalWidth - AfterCol, true
                );
            false ->
                <<>>
        end,
    BeforePad = max(0, StartCol - pi_utils:visible_width(BeforeText)),
    OverlayPad = max(0, OverlayWidth - OverlayW),
    Result =
        <<BeforeText/binary, (spaces(BeforePad))/binary,
            (pi_tui:segment_reset())/binary, OverlayText/binary,
            (spaces(OverlayPad))/binary, (pi_tui:segment_reset())/binary,
            AfterText/binary>>,
    case pi_utils:visible_width(Result) =< TotalWidth of
        true -> Result;
        false -> pi_utils:slice_by_column(Result, 0, TotalWidth, true)
    end.

paint_box(B, Screen, TotalWidth) ->
    Screen1 = paint_bg(B, Screen, TotalWidth),
    Screen2 = paint_lines(B, Screen1, TotalWidth),
    lists:foldl(
        fun(Child, Sc) -> paint_box(Child, Sc, TotalWidth) end,
        Screen2,
        maps:get(children, B)
    ).

paint_bg(#{bg := nil}, Screen, _TotalWidth) ->
    Screen;
paint_bg(B, Screen, TotalWidth) ->
    Rect = maps:get(rect, B),
    Clip = maps:get(clip, B),
    FirstRow = max(max(maps:get(y, Rect), maps:get(y, Clip)), 0),
    LastRow = min(
        min(
            maps:get(y, Rect) + maps:get(height, Rect),
            maps:get(y, Clip) + maps:get(height, Clip)
        ),
        length(Screen)
    ),
    case LastRow > FirstRow of
        false ->
            Screen;
        true ->
            Fill = pi_theme:paint_line(
                maps:get(bg, B), maps:get(width, Rect), <<>>
            ),
            paint_rows(
                Screen,
                FirstRow,
                LastRow,
                fun(_Row, Line) ->
                    composite_line(
                        Line,
                        Fill,
                        maps:get(x, Rect),
                        maps:get(width, Rect),
                        TotalWidth
                    )
                end
            )
    end.

paint_lines(#{lines := nil}, Screen, _TotalWidth) ->
    Screen;
paint_lines(B, Screen, TotalWidth) ->
    Rect = maps:get(rect, B),
    Clip = maps:get(clip, B),
    Lines = maps:get(lines, B),
    Offset = maps:get(line_offset, B),
    FirstRow = max(max(maps:get(y, Rect), maps:get(y, Clip)), 0),
    LastRow = min(
        min(
            maps:get(y, Rect) + maps:get(height, Rect),
            maps:get(y, Clip) + maps:get(height, Clip)
        ),
        length(Screen)
    ),
    case LastRow > FirstRow of
        false ->
            Screen;
        true ->
            paint_rows(
                Screen,
                FirstRow,
                LastRow,
                fun(Row, ScreenLine) ->
                    SourceIndex = Offset + Row - maps:get(y, Rect),
                    case SourceIndex >= 0 andalso SourceIndex < length(Lines) of
                        true ->
                            Line = lists:nth(SourceIndex + 1, Lines),
                            case
                                maps:get(x, Rect) =:= 0 andalso
                                    maps:get(width, Rect) >= TotalWidth andalso
                                    ScreenLine =:= <<>>
                            of
                                true ->
                                    Line;
                                false ->
                                    composite_line(
                                        ScreenLine,
                                        Line,
                                        maps:get(x, Rect),
                                        maps:get(width, Rect),
                                        TotalWidth
                                    )
                            end;
                        false ->
                            ScreenLine
                    end
                end
            )
    end.

paint_rows(Screen, Row, LastRow, Fun) when Row < LastRow ->
    paint_rows(
        replace_at(Screen, Row, Fun(Row, lists:nth(Row + 1, Screen))),
        Row + 1,
        LastRow,
        Fun
    );
paint_rows(Screen, _Row, _LastRow, _Fun) ->
    Screen.

render_layout_frame(Tree, Width, Height, Env) ->
    SafeWidth = max(1, Width),
    SafeHeight = max(1, Height),
    Clip = #{x => 0, y => 0, width => SafeWidth, height => SafeHeight},
    {Root, Primary} = layout_tree(
        Tree, 0, 0, SafeWidth, SafeHeight, Clip, nil, Env
    ),
    Lines = paint_box(Root, lists:duplicate(SafeHeight, <<>>), SafeWidth),
    #{lines => Lines, root => Root, primary_scroll_view => Primary}.

primary_combine(nil, Other) -> Other;
primary_combine(Value, _Other) -> Value.

spaces(N) ->
    binary:copy(<<" ">>, max(0, N)).

replace_at(List, Index, Value) ->
    {Before, [_Old | After]} = lists:split(Index, List),
    Before ++ [Value | After].

index1(List) ->
    index1(List, 0, []).

index1([], _I, Acc) -> lists:reverse(Acc);
index1([H | T], I, Acc) -> index1(T, I + 1, [{H, I} | Acc]).

or_default(nil, Default) -> Default;
or_default(Value, _Default) -> Value.

opt_raw(Key, Opts, Default) ->
    case lists:keyfind(Key, 1, Opts) of
        {Key, Value} -> Value;
        false -> Default
    end.
