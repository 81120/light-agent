-module(pi_read_file).

-export([create/0, create/1]).

-spec create() -> pi_tool:tool().
-spec create(nil | binary()) -> pi_tool:tool().

create() ->
    create(nil).

create(Cwd) ->
    pi_tool:build(
        <<"read_file">>,
        <<"Read a UTF-8 text file. Returns at most 2000 lines by default. Use offset ",
            "and limit to page through larger files.">>,
        pi_schema:obj(
            [
                {<<"path">>,
                    pi_schema:str([{description, <<"Path to the file">>}])},
                {<<"offset">>,
                    pi_schema:int([
                        {description,
                            <<"1-based line number to start reading from (default 1)">>}
                    ])},
                {<<"limit">>,
                    pi_schema:int([
                        {description,
                            <<"Maximum number of lines to return (default 2000)">>}
                    ])}
            ],
            [{required, [<<"path">>]}]
        ),
        fun(Context) ->
            Args = maps:get(args, Context),
            Path = pi_tool_helpers:string_arg(Args, <<"path">>),
            Content = read_file(pi_tool_helpers:resolve(Cwd, Path)),
            Lines = binary:split(Content, <<"\n">>, [global]),
            Total = length(Lines),
            Offset = max(1, pi_tool_helpers:int_arg(Args, <<"offset">>, 1)),
            Limit = max(1, pi_tool_helpers:int_arg(Args, <<"limit">>, 2000)),
            Shown = join_lines(take(drop(Lines, Offset - 1), Limit)),
            Last = min(Total, Offset - 1 + Limit),
            Text =
                case Offset > 1 orelse Last < Total of
                    true ->
                        <<Shown/binary, "\n\n[showing lines ",
                            (integer_to_binary(Offset))/binary, "-",
                            (integer_to_binary(Last))/binary, " of ",
                            (integer_to_binary(Total))/binary, "]">>;
                    false ->
                        Shown
                end,
            pi_tool:text(
                Text,
                [
                    {details, #{
                        <<"path">> => Path,
                        <<"total_lines">> => Total,
                        <<"offset">> => Offset,
                        <<"limit">> => Limit
                    }}
                ]
            )
        end,
        [{label, <<"Read file">>}]
    ).

read_file(Path) ->
    case file:read_file(Path) of
        {ok, Bin} ->
            Bin;
        {error, Reason} ->
            erlang:error(
                io_lib:format("could not read ~ts: ~p", [Path, Reason])
            )
    end.

drop(List, N) when N =< 0 -> List;
drop([], _N) -> [];
drop([_ | T], N) -> drop(T, N - 1).

take(_List, 0) -> [];
take([], _N) -> [];
take([H | T], N) -> [H | take(T, N - 1)].

join_lines([]) ->
    <<>>;
join_lines([H | T]) ->
    lists:foldl(fun(Line, Acc) -> <<Acc/binary, "\n", Line/binary>> end, H, T).
