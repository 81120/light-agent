-module(pi_markdown_render).

-export([
    find_sub/3,
    style_inline/1,
    render_block/2,
    render_markdown/2,
    render_markdown_lines/2
]).

-spec find_sub(binary(), binary(), integer()) -> non_neg_integer() | nil.
-spec style_inline(binary()) -> binary().
-spec render_block(integer(), pi_markdown_parse:block()) -> [binary()].
-spec render_markdown(integer(), binary()) -> [binary()].
-spec render_markdown_lines(integer(), binary()) -> [binary()].

-define(RESET, <<"\e[0m">>).
-define(BOLD_STYLE, <<"\e[1m">>).
-define(ITALIC_STYLE, <<"\e[3m">>).
-define(CODE_SPAN_STYLE, <<"\e[90m">>).
-define(HEADING_STYLE, <<"\e[1;97m">>).
-define(QUOTE_PREFIX_STYLE, <<"\e[90m">>).
-define(HR_STYLE, <<"\e[90m">>).
-define(CODE_BG, <<"\e[48;5;236m">>).

find_sub(S, Pattern, From0) ->
    From = max(0, From0),
    case From >= byte_size(S) of
        true ->
            nil;
        false ->
            case
                binary:match(S, Pattern, [{scope, {From, byte_size(S) - From}}])
            of
                {Pos, _Len} -> Pos;
                nomatch -> nil
            end
    end.

repeat(S, N) -> binary:copy(S, max(0, N)).

style_inline(Text) -> style_inline(Text, 0, []).

style_inline(Text, I, Acc) when I >= byte_size(Text) ->
    iolist_to_binary(lists:reverse(Acc));
style_inline(Text, I, Acc) ->
    N = byte_size(Text),
    C = binary:at(Text, I),
    IsBoldStart =
        C =:= $* andalso I + 1 < N andalso binary:at(Text, I + 1) =:= $*,
    case true of
        _ when C =:= $` ->
            case find_sub(Text, <<"`">>, I + 1) of
                nil ->
                    style_inline(Text, I + 1, [C | Acc]);
                Close ->
                    Content = binary_part(Text, I + 1, Close - I - 1),
                    style_inline(Text, Close + 1, [
                        ?RESET, Content, ?CODE_SPAN_STYLE | Acc
                    ])
            end;
        _ when IsBoldStart ->
            case find_sub(Text, <<"**">>, I + 2) of
                nil ->
                    style_inline(Text, I + 2, [<<"**">> | Acc]);
                Close ->
                    Content = binary_part(Text, I + 2, Close - I - 2),
                    style_inline(Text, Close + 2, [
                        ?RESET, Content, ?BOLD_STYLE | Acc
                    ])
            end;
        _ when C =:= $* ->
            case find_sub(Text, <<"*">>, I + 1) of
                nil ->
                    style_inline(Text, I + 1, [C | Acc]);
                Close ->
                    Content = binary_part(Text, I + 1, Close - I - 1),
                    style_inline(Text, Close + 1, [
                        ?RESET, Content, ?ITALIC_STYLE | Acc
                    ])
            end;
        _ when C =:= $[ ->
            case find_sub(Text, <<"](">>, I + 1) of
                nil ->
                    style_inline(Text, I + 1, [C | Acc]);
                Mid ->
                    case find_sub(Text, <<")">>, Mid + 2) of
                        nil ->
                            style_inline(Text, I + 1, [C | Acc]);
                        Close ->
                            Content = binary_part(Text, I + 1, Mid - I - 1),
                            style_inline(Text, Close + 1, [Content | Acc])
                    end
            end;
        _ ->
            style_inline(Text, I + 1, [C | Acc])
    end.

table_border(S) -> pi_theme:blue(S).

pad_cell(Text0, Width, Align) ->
    Text =
        case pi_utils:visible_width(Text0) =< Width of
            true ->
                Text0;
            false ->
                pi_truncate:truncate_to_width(Text0, Width, [
                    {ellipsis, <<16#2026/utf8>>}
                ])
        end,
    Padding = max(0, Width - pi_utils:visible_width(Text)),
    case Align of
        left ->
            <<Text/binary, (spaces(Padding))/binary>>;
        right ->
            <<(spaces(Padding))/binary, Text/binary>>;
        center ->
            Left = Padding div 2,
            <<
                (spaces(Left))/binary,
                Text/binary,
                (spaces(Padding - Left))/binary
            >>
    end.

render_table(Width, Header, Alignments0, Rows) ->
    Ncols = lists:foldl(fun(Row, Acc) -> max(Acc, length(Row)) end, 0, [
        Header | Rows
    ]),
    case Ncols of
        0 ->
            [];
        _ ->
            Normalize = fun(Cells) ->
                [nth_or_default(Cells, I, <<>>) || I <- lists:seq(0, Ncols - 1)]
            end,
            HeaderCells = [
                pi_theme:bold(style_inline(Cell))
             || Cell <- Normalize(Header)
            ],
            RowsCells = [
                [style_inline(Cell) || Cell <- Normalize(Row)]
             || Row <- Rows
            ],
            Alignments = [
                align_or_default(Alignments0, I)
             || I <- lists:seq(0, Ncols - 1)
            ],
            Overhead = 3 * Ncols + 1,
            case true of
                _ when Width < Overhead + Ncols ->
                    Separator = pi_theme:dim(
                        repeat(<<16#2500/utf8>>, max(1, Width))
                    ),
                    PlainRow = fun(Cells) ->
                        pi_wrap:wrap_text_with_ansi(
                            join(Cells, <<" | ">>), Width
                        )
                    end,
                    PlainRow(HeaderCells) ++ [Separator] ++
                        lists:append([
                            PlainRow(Row) ++ [Separator]
                         || Row <- RowsCells
                        ]);
                _ ->
                    Widths0 = lists:foldl(
                        fun(Cells, Widths) ->
                            Pairs = [
                                {I,
                                    max(
                                        lists:nth(I + 1, Widths),
                                        pi_utils:visible_width(Cell)
                                    )}
                             || {Cell, I} <- index1(Cells)
                            ],
                            lists:foldl(
                                fun({I, W}, Acc) -> replace_at(Acc, I, W) end,
                                Widths,
                                Pairs
                            )
                        end,
                        lists:duplicate(Ncols, 1),
                        [HeaderCells | RowsCells]
                    ),
                    Widths = shrink_widths(Widths0, Width - Overhead),
                    BorderLine = fun(Left, Mid, Right) ->
                        Parts = [
                            table_border(
                                repeat(
                                    <<16#2500/utf8>>,
                                    lists:nth(I + 1, Widths) + 2
                                )
                            )
                         || I <- lists:seq(0, Ncols - 1)
                        ],
                        <<
                            (table_border(Left))/binary,
                            (join(Parts, table_border(Mid)))/binary,
                            (table_border(Right))/binary
                        >>
                    end,
                    Bar = table_border(<<16#2502/utf8>>),
                    RenderRow = fun(Cells) ->
                        CellLines =
                            [
                                pi_wrap:wrap_text_with_ansi(
                                    nth_or_default(Cells, I, <<>>),
                                    max(1, lists:nth(I + 1, Widths))
                                )
                             || I <- lists:seq(0, Ncols - 1)
                            ],
                        Height = lists:foldl(
                            fun(Lines, Acc) -> max(Acc, length(Lines)) end,
                            1,
                            CellLines
                        ),
                        [
                            render_table_line(
                                Line, CellLines, Widths, Alignments, Ncols, Bar
                            )
                         || Line <- lists:seq(0, Height - 1)
                        ]
                    end,
                    Top = BorderLine(<<16#250C/utf8>>, <<16#252C/utf8>>, <<
                        16#2510/utf8
                    >>),
                    Bottom = BorderLine(<<16#2514/utf8>>, <<16#2534/utf8>>, <<
                        16#2518/utf8
                    >>),
                    Middle = BorderLine(<<16#251C/utf8>>, <<16#253C/utf8>>, <<
                        16#2524/utf8
                    >>),
                    RowLines = [RenderRow(Row) || Row <- RowsCells],
                    Body =
                        case RowLines of
                            [] ->
                                [];
                            [First | Rest] ->
                                lists:foldl(
                                    fun(Row, Acc) -> Acc ++ [Middle] ++ Row end,
                                    First,
                                    Rest
                                )
                        end,
                    [Top] ++ RenderRow(HeaderCells) ++ [Middle] ++ Body ++
                        [Bottom]
            end
    end.

shrink_widths(Widths, Available) ->
    case lists:sum(Widths) > Available of
        true ->
            {Widest, _WidestWidth} =
                lists:foldl(
                    fun({W, I}, {BI, BW}) ->
                        case W > BW of
                            true -> {I, W};
                            false -> {BI, BW}
                        end
                    end,
                    {-1, 1},
                    index1(Widths)
                ),
            case Widest of
                -1 ->
                    Widths;
                _ ->
                    shrink_widths(
                        replace_at(
                            Widths, Widest, lists:nth(Widest + 1, Widths) - 1
                        ),
                        Available
                    )
            end;
        false ->
            Widths
    end.

render_block(Width, {paragraph, Text}) ->
    pi_wrap:wrap_text_with_ansi(style_inline(Text), Width);
render_block(Width, {heading, _Level, Text}) ->
    Styled =
        <<?HEADING_STYLE/binary, (style_inline(Text))/binary, ?RESET/binary>>,
    pi_wrap:wrap_text_with_ansi(Styled, Width);
render_block(Width, {code, Body}) ->
    [
        pi_utils:apply_background_to_line(
            <<"  ", Line/binary>>,
            Width,
            fun(T) -> <<?CODE_BG/binary, T/binary, ?RESET/binary>> end
        )
     || Line <- binary:split(Body, <<"\n">>, [global])
    ];
render_block(Width, {uitem, Indent, Text}) ->
    Marker = <<(spaces(Indent * 2))/binary, 16#2022/utf8, " ">>,
    wrap_list_item(
        pi_wrap:wrap_text_with_ansi(
            style_inline(Text), max(1, Width - byte_size(Marker))
        ),
        Marker
    );
render_block(Width, {oitem, Indent, Number, Text}) ->
    Marker = <<
        (spaces(Indent * 2))/binary, (integer_to_binary(Number))/binary, ". "
    >>,
    wrap_list_item(
        pi_wrap:wrap_text_with_ansi(
            style_inline(Text), max(1, Width - byte_size(Marker))
        ),
        Marker
    );
render_block(Width, {quote, Text}) ->
    Wrapped = pi_wrap:wrap_text_with_ansi(
        style_inline(Text), max(1, Width - 2)
    ),
    [
        <<?QUOTE_PREFIX_STYLE/binary, 16#2502/utf8, ?RESET/binary, " ",
            Line/binary>>
     || Line <- Wrapped
    ];
render_block(Width, hr) ->
    [
        <<?HR_STYLE/binary, (repeat(<<16#2500/utf8>>, Width))/binary,
            ?RESET/binary>>
    ];
render_block(Width, {table, Header, Alignments, Rows}) ->
    render_table(Width, Header, Alignments, Rows).

wrap_list_item([First | Rest], Marker) ->
    [
        <<Marker/binary, First/binary>>
        | [<<(spaces(byte_size(Marker)))/binary, Line/binary>> || Line <- Rest]
    ].

render_markdown_lines(Width, Text) ->
    case pi_markdown_parse:parse_blocks(Text) of
        [] -> [<<>>];
        Blocks -> join_blocks(Blocks, Width)
    end.

render_markdown(Width, Text) -> render_markdown_lines(Width, Text).

join_blocks([], _Width) ->
    [];
join_blocks([Block | Rest], Width) ->
    Lines = render_block(Width, Block),
    case true of
        _ when Rest =:= [] ->
            Lines;
        _ ->
            case list_block(Block) andalso list_block(hd(Rest)) of
                true -> Lines ++ join_blocks(Rest, Width);
                false -> Lines ++ [<<>>] ++ join_blocks(Rest, Width)
            end
    end.

list_block({uitem, _, _}) -> true;
list_block({oitem, _, _, _}) -> true;
list_block(_) -> false.

align_or_default(List, I) ->
    case nth_or_nil(List, I) of
        nil -> left;
        V -> V
    end.

spaces(N) -> binary:copy(<<" ">>, max(0, N)).

replace_at(List, Index, Value) ->
    {Before, [_Old | After]} = lists:split(Index, List),
    Before ++ [Value | After].

index1(List) ->
    index1(List, 0, []).

index1([], _I, Acc) -> lists:reverse(Acc);
index1([H | T], I, Acc) -> index1(T, I + 1, [{H, I} | Acc]).

nth_or_nil(_List, N) when N < 0 -> nil;
nth_or_nil(List, N) ->
    try
        lists:nth(N + 1, List)
    catch
        _:_ -> nil
    end.

nth_or_default(_List, N, Default) when N < 0 -> Default;
nth_or_default(List, N, Default) ->
    try
        lists:nth(N + 1, List)
    catch
        _:_ -> Default
    end.

join([], _Sep) ->
    <<>>;
join([H | T], Sep) ->
    lists:foldl(fun(X, Acc) -> <<Acc/binary, Sep/binary, X/binary>> end, H, T).

render_table_line(Line, CellLines, Widths, Alignments, Ncols, Bar) ->
    PaddedCells =
        [
            pad_cell(
                nth_or_default(
                    lists:nth(I + 1, CellLines),
                    Line,
                    <<>>
                ),
                lists:nth(I + 1, Widths),
                lists:nth(I + 1, Alignments)
            )
         || I <- lists:seq(0, Ncols - 1)
        ],
    <<Bar/binary, " ", (join(PaddedCells, <<" ", Bar/binary, " ">>))/binary,
        " ", Bar/binary>>.
