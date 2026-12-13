-module(pi_markdown_parse).

-export([
    leading_whitespace/1,
    count_leading_hashes/1,
    is_hr/1,
    split_table_row/1,
    is_table_delimiter_row/1,
    alignment_of_cell/1,
    table_column_count/1,
    is_table_start/2,
    parse_ordered_item/1,
    parse_blocks/1
]).

-export_type([block/0]).

-type block() ::
    {paragraph, binary()}
    | {heading, non_neg_integer(), binary()}
    | {code, binary()}
    | {uitem, non_neg_integer(), binary()}
    | {oitem, non_neg_integer(), integer(), binary()}
    | {quote, binary()}
    | hr
    | {table, [binary()], [left | right | center], [[binary()]]}.

-spec leading_whitespace(binary()) -> non_neg_integer().
-spec count_leading_hashes(binary()) -> non_neg_integer().
-spec is_hr(binary()) -> boolean().
-spec split_table_row(binary()) -> [binary()].
-spec is_table_delimiter_row(binary()) -> boolean().
-spec alignment_of_cell(binary()) -> left | right | center.
-spec table_column_count(binary()) -> non_neg_integer().
-spec is_table_start([binary()], non_neg_integer()) -> boolean().
-spec parse_ordered_item(binary()) -> {integer(), binary()} | nil.
-spec parse_blocks(binary()) -> [block()].

leading_whitespace(Line) -> leading_whitespace(Line, 0).

leading_whitespace(Line, I) ->
    case
        I < byte_size(Line) andalso
            (binary:at(Line, I) =:= 16#20 orelse binary:at(Line, I) =:= 16#09)
    of
        true -> leading_whitespace(Line, I + 1);
        false -> I
    end.

count_leading_hashes(Line) -> count_leading_hashes(Line, 0).

count_leading_hashes(Line, I) ->
    case I < byte_size(Line) andalso binary:at(Line, I) =:= $# of
        true -> count_leading_hashes(Line, I + 1);
        false -> I
    end.

is_hr(Line) ->
    Stripped = string:trim(Line),
    byte_size(Stripped) >= 3 andalso only_hr_chars(Stripped).

only_hr_chars(<<>>) ->
    true;
only_hr_chars(<<C, Rest/binary>>) when C =:= $-; C =:= $_; C =:= $* ->
    only_hr_chars(Rest);
only_hr_chars(_) ->
    false.

split_table_row(Line) ->
    Stripped0 = string:trim(Line),
    Stripped1 = chop_prefix(Stripped0, <<"|">>),
    Stripped = chop_suffix(Stripped1, <<"|">>),
    {Cells, Buf} = split_table_row_loop(Stripped, [], <<>>, false, false),
    lists:reverse([string:trim(Buf) | Cells]).

split_table_row_loop(<<>>, Cells, Buf, _InCode, _Escaped) ->
    {Cells, Buf};
split_table_row_loop(<<C, Rest/binary>>, Cells, Buf, _InCode, true) ->
    split_table_row_loop(Rest, Cells, <<Buf/binary, C>>, false, false);
split_table_row_loop(<<$\\, Rest/binary>>, Cells, Buf, InCode, false) ->
    split_table_row_loop(Rest, Cells, Buf, InCode, true);
split_table_row_loop(<<$`, Rest/binary>>, Cells, Buf, InCode, false) ->
    split_table_row_loop(Rest, Cells, <<Buf/binary, "`">>, not InCode, false);
split_table_row_loop(<<$|, Rest/binary>>, Cells, Buf, InCode, false) ->
    case InCode of
        true ->
            split_table_row_loop(
                Rest, Cells, <<Buf/binary, "|">>, InCode, false
            );
        false ->
            split_table_row_loop(
                Rest, [string:trim(Buf) | Cells], <<>>, InCode, false
            )
    end;
split_table_row_loop(<<C, Rest/binary>>, Cells, Buf, InCode, false) ->
    split_table_row_loop(Rest, Cells, <<Buf/binary, C>>, InCode, false).

chop_prefix(S, Prefix) ->
    case starts_with(S, Prefix) of
        true ->
            binary_part(S, byte_size(Prefix), byte_size(S) - byte_size(Prefix));
        false ->
            S
    end.

chop_suffix(S, Suffix) ->
    case ends_with(S, Suffix) andalso byte_size(S) >= byte_size(Suffix) of
        true -> binary_part(S, 0, byte_size(S) - byte_size(Suffix));
        false -> S
    end.

is_table_delimiter_row(Line) ->
    Cells = split_table_row(Line),
    lists:all(fun is_delimiter_cell/1, Cells).

is_delimiter_cell(Cell0) ->
    Cell1 = chop_prefix(Cell0, <<":">>),
    Cell = chop_suffix(Cell1, <<":">>),
    byte_size(Cell) >= 1 andalso all_dashes(Cell).

all_dashes(<<>>) -> true;
all_dashes(<<$-, Rest/binary>>) -> all_dashes(Rest);
all_dashes(_) -> false.

alignment_of_cell(Cell) ->
    Left = starts_with(Cell, <<":">>),
    Right = ends_with(Cell, <<":">>),
    case true of
        _ when Left andalso Right -> center;
        _ when Right -> right;
        _ -> left
    end.

table_column_count(Line) -> length(split_table_row(Line)).

is_table_start(Lines, Index) ->
    Header = nth_or_nil(Lines, Index),
    Delimiter = nth_or_nil(Lines, Index + 1),
    Header =/= nil andalso Delimiter =/= nil andalso
        binary:match(Header, <<"|">>) =/= nomatch andalso
        is_table_delimiter_row(Delimiter) andalso
        table_column_count(Header) =:= table_column_count(Delimiter).

parse_ordered_item(S) ->
    {EndOfDigits, Number} = parse_ordered_digits(S, 0, 0),
    N = byte_size(S),
    case EndOfDigits =:= 0 orelse EndOfDigits + 1 >= N of
        true ->
            nil;
        false ->
            case binary:at(S, EndOfDigits) of
                $. ->
                    case binary:at(S, EndOfDigits + 1) of
                        16#20 ->
                            {Number,
                                binary_part(
                                    S, EndOfDigits + 2, N - EndOfDigits - 2
                                )};
                        _ ->
                            nil
                    end;
                _ ->
                    nil
            end
    end.

parse_ordered_digits(S, I, Acc) ->
    case
        I < byte_size(S) andalso binary:at(S, I) >= $0 andalso
            binary:at(S, I) =< $9
    of
        true ->
            parse_ordered_digits(S, I + 1, Acc * 10 + (binary:at(S, I) - $0));
        false ->
            {I, Acc}
    end.

parse_blocks(Text) ->
    Lines = binary:split(Text, <<"\n">>, [global]),
    Count = length(Lines),
    {Blocks0, Paragraph, InCode, CodeLines} =
        parse_blocks_loop(Lines, Count, 0, [], [], false, []),
    {Blocks1, _} = flush_paragraph(Blocks0, Paragraph),
    {Blocks2, _} =
        case InCode of
            true -> flush_code(Blocks1, CodeLines);
            false -> {Blocks1, []}
        end,
    lists:reverse(Blocks2).

parse_blocks_loop(_Lines, Count, I, Blocks, Paragraph, InCode, CodeLines) when
    I >= Count
->
    {Blocks, Paragraph, InCode, CodeLines};
parse_blocks_loop(Lines, Count, I, Blocks, Paragraph, InCode, CodeLines) ->
    Line = lists:nth(I + 1, Lines),
    {B1, P1, IC1, CL1, Next} =
        case true of
            _ when InCode ->
                case starts_with(Line, <<"```">>) of
                    true ->
                        {B, _} = flush_code(Blocks, CodeLines),
                        {B, Paragraph, false, [], I + 1};
                    false ->
                        {Blocks, Paragraph, true, [Line | CodeLines], I + 1}
                end;
            _ ->
                case starts_with(Line, <<"```">>) of
                    true ->
                        {B, _} = flush_paragraph(Blocks, Paragraph),
                        {B, [], true, [], I + 1};
                    false ->
                        case string:trim(Line) of
                            <<>> ->
                                {B, _} = flush_paragraph(Blocks, Paragraph),
                                {B, [], false, [], I + 1};
                            _ ->
                                case is_table_start(Lines, I) of
                                    true ->
                                        {B, _} = flush_paragraph(
                                            Blocks, Paragraph
                                        ),
                                        Header = split_table_row(Line),
                                        Delimiter = lists:nth(I + 2, Lines),
                                        Alignments = [
                                            alignment_of_cell(C)
                                         || C <- split_table_row(Delimiter)
                                        ],
                                        {Rows, J} = collect_table_rows(
                                            Lines, Count, I + 2, []
                                        ),
                                        {
                                            [
                                                {table, Header, Alignments,
                                                    Rows}
                                                | B
                                            ],
                                            [],
                                            false,
                                            [],
                                            J
                                        };
                                    false ->
                                        case is_hr(Line) of
                                            true ->
                                                {B, _} = flush_paragraph(
                                                    Blocks, Paragraph
                                                ),
                                                {
                                                    [hr | B],
                                                    [],
                                                    false,
                                                    [],
                                                    I + 1
                                                };
                                            false ->
                                                parse_regular_line(
                                                    Line,
                                                    Lines,
                                                    I,
                                                    Blocks,
                                                    Paragraph
                                                )
                                        end
                                end
                        end
                end
        end,
    parse_blocks_loop(Lines, Count, Next, B1, P1, IC1, CL1).

parse_regular_line(Line, _Lines, I, Blocks, Paragraph) ->
    Ws = leading_whitespace(Line),
    Stripped = string:trim(Line),
    Level = count_leading_hashes(Stripped),
    IsHeading =
        Level > 0 andalso Level =< 4 andalso Level < byte_size(Stripped) andalso
            binary:at(Stripped, Level) =:= 16#20,
    case true of
        _ when IsHeading ->
            {B, _} = flush_paragraph(Blocks, Paragraph),
            Heading = string:trim(
                binary_part(Stripped, Level, byte_size(Stripped) - Level)
            ),
            {[{heading, Level, Heading} | B], [], false, [], I + 1};
        _ ->
            case starts_with(Stripped, <<"> ">>) of
                true ->
                    {B, _} = flush_paragraph(Blocks, Paragraph),
                    QuoteText = binary_part(
                        Stripped, 2, byte_size(Stripped) - 2
                    ),
                    {[{quote, QuoteText} | B], [], false, [], I + 1};
                false ->
                    IsUl =
                        starts_with(Stripped, <<"- ">>) orelse
                            (starts_with(Stripped, <<"* ">>) andalso
                                parse_ordered_item(Stripped) =:= nil andalso
                                not is_hr(Line)),
                    case IsUl of
                        true ->
                            {B, _} = flush_paragraph(Blocks, Paragraph),
                            Item = binary_part(
                                Stripped, 2, byte_size(Stripped) - 2
                            ),
                            {
                                [{uitem, Ws div 2, Item} | B],
                                [],
                                false,
                                [],
                                I + 1
                            };
                        false ->
                            case parse_ordered_item(Stripped) of
                                {Number, Content} ->
                                    {B, _} = flush_paragraph(Blocks, Paragraph),
                                    {
                                        [
                                            {oitem, Ws div 2, Number, Content}
                                            | B
                                        ],
                                        [],
                                        false,
                                        [],
                                        I + 1
                                    };
                                nil ->
                                    {Blocks, [Line | Paragraph], false, [],
                                        I + 1}
                            end
                    end
            end
    end.

collect_table_rows(_Lines, Count, J, Acc) when J >= Count ->
    {lists:reverse(Acc), J};
collect_table_rows(Lines, Count, J, Acc) ->
    Line = lists:nth(J + 1, Lines),
    case
        string:trim(Line) =/= <<>> andalso
            binary:match(Line, <<"|">>) =/= nomatch
    of
        true ->
            collect_table_rows(Lines, Count, J + 1, [
                split_table_row(Line) | Acc
            ]);
        false ->
            {lists:reverse(Acc), J}
    end.

flush_paragraph(Blocks, []) ->
    {Blocks, []};
flush_paragraph(Blocks, Paragraph) ->
    {[{paragraph, join(lists:reverse(Paragraph), <<" ">>)} | Blocks], []}.

flush_code(Blocks, CodeLines) ->
    {[{code, join(lists:reverse(CodeLines), <<"\n">>)} | Blocks], []}.

starts_with(Bin, Prefix) ->
    byte_size(Bin) >= byte_size(Prefix) andalso
        binary_part(Bin, 0, byte_size(Prefix)) =:= Prefix.

ends_with(Bin, Suffix) ->
    BinSize = byte_size(Bin),
    SuffixSize = byte_size(Suffix),
    BinSize >= SuffixSize andalso
        binary_part(Bin, BinSize - SuffixSize, SuffixSize) =:= Suffix.

join([], _Sep) ->
    <<>>;
join([H | T], Sep) ->
    lists:foldl(fun(X, Acc) -> <<Acc/binary, Sep/binary, X/binary>> end, H, T).

nth_or_nil(List, N) ->
    try
        lists:nth(N + 1, List)
    catch
        _:_ -> nil
    end.
