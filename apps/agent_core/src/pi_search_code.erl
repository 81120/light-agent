-module(pi_search_code).

-export([create/0, create/1]).

-define(TIMEOUT, 30000).
-define(MAX_LINE, 500).

-spec create() -> pi_tool:tool().
-spec create(nil | binary()) -> pi_tool:tool().

create() ->
    create(nil).

create(Cwd) ->
    pi_tool:build(
        <<"search_code">>,
        <<"Search code, symbols, and text with ripgrep. Returns file:line:column ",
            "matches within the agent's workspace. Supports regex (default) or ",
            "literal queries, glob and file-type filters, whole-word matching, and ",
            "smart-case or case-sensitive search.">>,
        pi_schema:obj(
            [
                {<<"query">>,
                    pi_schema:str([
                        {description,
                            <<"Search pattern (regular expression unless literal=true)">>}
                    ])},
                {<<"path">>,
                    pi_schema:str([
                        {description,
                            <<"File or directory to search (default \".\")">>}
                    ])},
                {<<"glob">>,
                    pi_schema:str([
                        {description,
                            <<"Optional file glob filter, e.g. *.erl or **/*.{ts,tsx}">>}
                    ])},
                {<<"type">>,
                    pi_schema:str([
                        {description,
                            <<"Optional ripgrep file type, e.g. erlang or rust">>}
                    ])},
                {<<"literal">>, #{<<"type">> => <<"boolean">>}},
                {<<"case_sensitive">>, #{
                    <<"type">> => <<"boolean">>,
                    <<"description">> =>
                        <<"Case-sensitive search (default: smart-case)">>
                }},
                {<<"whole_word">>, #{
                    <<"type">> => <<"boolean">>,
                    <<"description">> => <<"Match whole words only">>
                }},
                {<<"limit">>,
                    pi_schema:int([
                        {description,
                            <<"Maximum number of matches to return (default 100)">>}
                    ])}
            ],
            [{required, [<<"query">>]}]
        ),
        fun(Context) ->
            execute(
                Cwd,
                maps:get(args, Context),
                maps:get(signal, Context)
            )
        end,
        [{label, <<"Search code">>}]
    ).

execute(Cwd, Args, Signal) ->
    try
        case pi_signal:aborted(Signal) of
            true ->
                tool_error(<<"Operation aborted">>);
            false ->
                execute_unsafe(Cwd, Args, Signal)
        end
    catch
        error:Reason ->
            tool_error(format_term(Reason))
    end.

execute_unsafe(Cwd, Args, Signal) ->
    Query = pi_tool_helpers:string_arg(Args, <<"query">>),
    PathArg = optional_string_arg(Args, <<"path">>, <<".">>),
    Glob = optional_string_arg(Args, <<"glob">>, <<>>),
    FileType = optional_string_arg(Args, <<"type">>, <<>>),
    Literal = bool_arg(Args, <<"literal">>, false),
    CaseSensitive = bool_arg(Args, <<"case_sensitive">>, false),
    WholeWord = bool_arg(Args, <<"whole_word">>, false),
    Limit = clamp(
        pi_tool_helpers:int_arg(Args, <<"limit">>, 100), 1, 500
    ),
    Root = filename:absname(pi_tool_helpers:resolve(Cwd, PathArg)),
    case filelib:is_file(Root) orelse filelib:is_dir(Root) of
        false ->
            tool_error(<<"path does not exist: ", PathArg/binary>>);
        true ->
            case find_rg() of
                not_found ->
                    tool_error(
                        <<"ripgrep (rg) was not found; install ripgrep or set RG_BIN">>
                    );
                {ok, RgPath} ->
                    case pi_signal:aborted(Signal) of
                        true ->
                            tool_error(<<"Operation aborted">>);
                        false ->
                            search(
                                Cwd,
                                RgPath,
                                Query,
                                Root,
                                #{
                                    glob => Glob,
                                    type => FileType,
                                    literal => Literal,
                                    case_sensitive => CaseSensitive,
                                    whole_word => WholeWord
                                },
                                Limit
                            )
                    end
            end
    end.

search(Cwd, RgPath, Query, Root, Opts, Limit) ->
    Args = rg_args(Query, Root, Opts),
    case run_rg(RgPath, Args, Limit + 1, ?TIMEOUT) of
        {ok, RawMatches, Truncated, TimedOut} ->
            Matches = [
                finalize_match(Cwd, Match)
             || Match <- take(RawMatches, Limit)
            ],
            render(Query, Matches, Truncated, TimedOut);
        {error, Status} ->
            tool_error(
                <<"ripgrep failed with exit code ",
                    (integer_to_binary(Status))/binary>>
            )
    end.

rg_args(Query, Root, Opts) ->
    Options0 = [
        "--json",
        "--color=never",
        "--no-heading",
        "--no-messages"
    ],
    Options1 =
        case maps:get(case_sensitive, Opts) of
            true -> Options0 ++ ["--case-sensitive"];
            false -> Options0 ++ ["--smart-case"]
        end,
    Options2 =
        case maps:get(literal, Opts) of
            true -> Options1 ++ ["--fixed-strings"];
            false -> Options1
        end,
    Options3 =
        case maps:get(whole_word, Opts) of
            true -> Options2 ++ ["--word-regexp"];
            false -> Options2
        end,
    Options4 = append_option(
        Options3, "--glob", maps:get(glob, Opts)
    ),
    Options5 = append_option(
        Options4, "--type", maps:get(type, Opts)
    ),
    Options5 ++
        [
            "--",
            binary_to_list(Query),
            binary_to_list(Root)
        ].

append_option(Options, _Flag, <<>>) ->
    Options;
append_option(Options, Flag, Value) ->
    Options ++ [Flag, binary_to_list(Value)].

run_rg(RgPath, Args, Cap, Timeout) ->
    try
        Port = open_port(
            {spawn_executable, RgPath},
            [binary, exit_status, {args, Args}]
        ),
        collect_rg(Port, <<>>, [], Cap, Timeout)
    catch
        error:Reason ->
            erlang:error(Reason)
    end.

collect_rg(Port, Buffer, Acc, Cap, Timeout) ->
    receive
        {Port, {data, Data}} ->
            {Lines, Rest} = split_lines(<<Buffer/binary, Data/binary>>),
            {Acc1, Done} = parse_rg_lines(Lines, Acc, Cap),
            case Done of
                true ->
                    close_port(Port),
                    {ok, lists:reverse(Acc1), true, false};
                false ->
                    collect_rg(Port, Rest, Acc1, Cap, Timeout)
            end;
        {Port, {exit_status, Status}} ->
            {Lines, _Rest} = split_lines(Buffer),
            {Acc1, _Done} = parse_rg_lines(Lines, Acc, Cap),
            case Status of
                0 ->
                    {ok, lists:reverse(Acc1), false, false};
                1 ->
                    {ok, lists:reverse(Acc1), false, false};
                _ ->
                    {error, Status}
            end
    after Timeout ->
        close_port(Port),
        {ok, lists:reverse(Acc), true, true}
    end.

close_port(Port) ->
    _ =
        try
            port_close(Port)
        catch
            _:_ -> ok
        end,
    flush_port(Port),
    ok.

flush_port(Port) ->
    receive
        {Port, _Info} -> flush_port(Port)
    after 0 ->
        ok
    end.

split_lines(Bin) ->
    split_lines(Bin, []).

split_lines(Bin, Acc) ->
    case binary:split(Bin, <<"\n">>) of
        [Line, Rest] ->
            Trimmed = string:trim(Line),
            case Trimmed of
                <<>> -> split_lines(Rest, Acc);
                _ -> split_lines(Rest, [Trimmed | Acc])
            end;
        [Rest] ->
            {lists:reverse(Acc), Rest}
    end.

parse_rg_lines(Lines, Acc, Cap) ->
    lists:foldl(
        fun(Line, {Matches, Done}) ->
            case Done of
                true ->
                    {Matches, true};
                false ->
                    case parse_rg_line(Line) of
                        {ok, Match} ->
                            Matches1 = [Match | Matches],
                            {
                                Matches1,
                                length(Matches1) >= Cap
                            };
                        ignore ->
                            {Matches, false}
                    end
            end
        end,
        {Acc, false},
        Lines
    ).

parse_rg_line(Line) ->
    try json:decode(Line) of
        #{<<"type">> := <<"match">>, <<"data">> := Data} when is_map(Data) ->
            match_from_data(Data);
        _ ->
            ignore
    catch
        _:_ -> ignore
    end.

match_from_data(Data) ->
    Path = text_object(maps:get(<<"path">>, Data, #{})),
    LineText = text_object(maps:get(<<"lines">>, Data, #{})),
    LineNumber = maps:get(<<"line_number">>, Data, 0),
    Submatches = maps:get(<<"submatches">>, Data, []),
    case is_binary(Path) andalso is_binary(LineText) of
        true ->
            {Column, MatchText} = first_submatch(Submatches),
            {ok, #{
                path => Path,
                line => int_or_zero(LineNumber),
                column => Column,
                text => trim_line(LineText),
                match => MatchText
            }};
        false ->
            ignore
    end.

text_object(Object) when is_map(Object) ->
    case maps:get(<<"text">>, Object, nil) of
        Text when is_binary(Text) -> Text;
        _ -> nil
    end;
text_object(_Object) ->
    nil.

first_submatch([#{<<"start">> := Start} = Submatch | _Rest]) when
    is_integer(Start)
->
    Match = text_object(maps:get(<<"match">>, Submatch, #{})),
    {Start + 1, default_binary(Match, <<>>)};
first_submatch(_Submatches) ->
    {1, <<>>}.

int_or_zero(Value) when is_integer(Value) -> Value;
int_or_zero(_Value) -> 0.

default_binary(Value, _Default) when is_binary(Value) -> Value;
default_binary(_Value, Default) -> Default.

trim_line(Line) ->
    Trimmed = strip_newline(Line),
    case byte_size(Trimmed) > ?MAX_LINE of
        true ->
            <<(binary_part(Trimmed, 0, ?MAX_LINE))/binary, "...">>;
        false ->
            Trimmed
    end.

strip_newline(Line) ->
    Len = byte_size(Line),
    case Len > 0 andalso binary_part(Line, Len - 1, 1) =:= <<"\n">> of
        true ->
            strip_newline(binary_part(Line, 0, Len - 1));
        false ->
            case Len > 0 andalso binary_part(Line, Len - 1, 1) =:= <<"\r">> of
                true -> binary_part(Line, 0, Len - 1);
                false -> Line
            end
    end.

finalize_match(Cwd, #{path := RawPath} = Match) ->
    Match#{path := display_path(Cwd, RawPath)}.

display_path(nil, Path) ->
    Path;
display_path(Cwd, Path) ->
    case filename:pathtype(Path) of
        absolute -> relative_to_cwd(Cwd, Path);
        _ -> Path
    end.

relative_to_cwd(Cwd, Abs) ->
    CwdParts = filename:split(filename:absname(Cwd)),
    AbsParts = filename:split(Abs),
    case strip_prefix(CwdParts, AbsParts) of
        {ok, []} ->
            <<".">>;
        {ok, Rest} ->
            filename:join(Rest);
        error ->
            Abs
    end.

strip_prefix([], Rest) ->
    {ok, Rest};
strip_prefix([Head | T1], [Head | T2]) ->
    strip_prefix(T1, T2);
strip_prefix(_CwdParts, _AbsParts) ->
    error.

render(Query, Matches, Truncated, TimedOut) ->
    Count = length(Matches),
    EntryMaps = [
        #{
            <<"path">> => maps:get(path, Match),
            <<"line">> => maps:get(line, Match),
            <<"column">> => maps:get(column, Match),
            <<"text">> => maps:get(text, Match),
            <<"match">> => maps:get(match, Match)
        }
     || Match <- Matches
    ],
    Details = #{
        <<"query">> => Query,
        <<"count">> => Count,
        <<"truncated">> => Truncated,
        <<"timed_out">> => TimedOut,
        <<"matches">> => EntryMaps
    },
    case Matches of
        [] ->
            Text =
                case TimedOut of
                    true -> <<"(no matches before timeout)">>;
                    false -> <<"(no matches)">>
                end,
            pi_tool:text(Text, [{details, Details}]);
        _ ->
            Lines = [
                format_match(Match)
             || Match <- Matches
            ],
            Body = iolist_to_binary(lists:join(<<"\n">>, Lines)),
            Note =
                case {Truncated, TimedOut} of
                    {true, true} ->
                        <<"\n\n[results truncated; search timed out after ",
                            (integer_to_binary(?TIMEOUT))/binary, "ms]">>;
                    {true, false} ->
                        <<"\n\n[showing first ",
                            (integer_to_binary(Count))/binary,
                            " matches; results truncated]">>;
                    {false, true} ->
                        <<"\n\n[search timed out after ",
                            (integer_to_binary(?TIMEOUT))/binary, "ms]">>;
                    {false, false} ->
                        <<>>
                end,
            pi_tool:text(<<Body/binary, Note/binary>>, [{details, Details}])
    end.

format_match(Match) ->
    iolist_to_binary([
        maps:get(path, Match),
        <<":">>,
        integer_to_binary(maps:get(line, Match)),
        <<":">>,
        integer_to_binary(maps:get(column, Match)),
        <<": ">>,
        maps:get(text, Match)
    ]).

find_rg() ->
    case os:getenv("RG_BIN") of
        false ->
            find_rg_on_path();
        "" ->
            find_rg_on_path();
        Path ->
            case filelib:is_regular(Path) of
                true -> {ok, Path};
                false -> find_rg_on_path()
            end
    end.

find_rg_on_path() ->
    case os:find_executable("rg") of
        false ->
            find_common_rg([
                "/opt/homebrew/bin/rg",
                "/usr/local/bin/rg",
                "/usr/bin/rg"
            ]);
        Path ->
            {ok, Path}
    end.

find_common_rg([]) ->
    not_found;
find_common_rg([Path | Rest]) ->
    case filelib:is_regular(Path) of
        true -> {ok, Path};
        false -> find_common_rg(Rest)
    end.

optional_string_arg(Args, Name, Default) ->
    case maps:find(Name, Args) of
        {ok, Value} when is_binary(Value) ->
            Value;
        {ok, _Other} ->
            erlang:error(<<"argument must be a string: ", Name/binary>>);
        error ->
            Default
    end.

bool_arg(Args, Name, Default) ->
    case maps:find(Name, Args) of
        {ok, Value} when is_boolean(Value) ->
            Value;
        {ok, _Other} ->
            erlang:error(<<"argument must be a boolean: ", Name/binary>>);
        error ->
            Default
    end.

clamp(Value, Low, High) ->
    max(Low, min(High, Value)).

take(_List, 0) ->
    [];
take([], _N) ->
    [];
take([Head | Tail], N) ->
    [Head | take(Tail, N - 1)].

format_term(Term) ->
    iolist_to_binary(io_lib:format("~p", [Term])).

tool_error(Message) ->
    pi_tool:text(Message, [{is_error, true}]).
