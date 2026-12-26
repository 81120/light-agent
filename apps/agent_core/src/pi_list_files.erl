-module(pi_list_files).

-include_lib("kernel/include/file.hrl").

-export([create/0, create/1]).

-spec create() -> pi_tool:tool().
-spec create(nil | binary()) -> pi_tool:tool().

create() ->
    create(nil).

create(Cwd) ->
    pi_tool:build(
        <<"list_files">>,
        <<"List files and directories under a directory. Without glob, lists the ",
            "directory's immediate entries. With glob, searches recursively and ",
            "filters entries by pattern (supports *, ?, ** and [..]); a glob without ",
            "'/' also matches basenames.">>,
        pi_schema:obj(
            [
                {<<"path">>,
                    pi_schema:str([
                        {description,
                            <<"Directory path to list (default \".\")">>}
                    ])},
                {<<"glob">>,
                    pi_schema:str([
                        {description,
                            <<"Optional glob pattern such as **/*.erl or *.md">>}
                    ])},
                {<<"max_depth">>,
                    pi_schema:int([
                        {description,
                            <<"Maximum depth for glob searches (default 10)">>}
                    ])},
                {<<"limit">>,
                    pi_schema:int([
                        {description,
                            <<"Maximum number of entries to return (default 200)">>}
                    ])}
            ],
            []
        ),
        fun(Context) ->
            execute(
                Cwd,
                maps:get(args, Context),
                maps:get(signal, Context)
            )
        end,
        [{label, <<"List files">>}]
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
    PathArg = optional_string_arg(Args, <<"path">>, <<".">>),
    Glob = optional_string_arg(Args, <<"glob">>, <<>>),
    MaxDepth = clamp(
        pi_tool_helpers:int_arg(Args, <<"max_depth">>, 10), 1, 50
    ),
    Limit = clamp(pi_tool_helpers:int_arg(Args, <<"limit">>, 200), 1, 2000),
    Root = pi_tool_helpers:resolve(Cwd, PathArg),
    RootAbs = filename:absname(Root),
    case file:read_file_info(RootAbs) of
        {ok, #file_info{type = directory}} ->
            Entries =
                case Glob of
                    <<>> ->
                        sort_entries(list_children(RootAbs));
                    _ ->
                        sort_entries(
                            collect_glob(RootAbs, Glob, MaxDepth, Signal)
                        )
                end,
            Total = length(Entries),
            Shown = take(Entries, Limit),
            BaseDisplay = display_base(Cwd, RootAbs),
            Displayed = [
                {display_entry(BaseDisplay, Rel), Type}
             || {Rel, Type} <- Shown
            ],
            render(Displayed, Total, Limit);
        {ok, _Info} ->
            tool_error(<<"not a directory: ", PathArg/binary>>);
        {error, Reason} ->
            tool_error(
                <<"could not list ", PathArg/binary, ": ",
                    (format_term(Reason))/binary>>
            )
    end.

list_children(DirAbs) ->
    Names = read_dir_names(DirAbs),
    lists:filtermap(
        fun(Name) ->
            Full = filename:join(DirAbs, Name),
            case file:read_link_info(Full) of
                {ok, Info} -> {true, {Name, type_of(Info)}};
                {error, _} -> false
            end
        end,
        Names
    ).

collect_glob(RootAbs, Glob, MaxDepth, Signal) ->
    Matcher = compile_glob(Glob),
    walk(RootAbs, <<>>, 1, MaxDepth, Matcher, [], Signal).

walk(DirAbs, RelPrefix, Depth, MaxDepth, Matcher, Acc, Signal) ->
    case pi_signal:aborted(Signal) of
        true ->
            Acc;
        false ->
            Names = read_dir_names(DirAbs),
            lists:foldl(
                fun(Name, Acc1) ->
                    Rel = join_rel(RelPrefix, Name),
                    Full = filename:join(DirAbs, Name),
                    case file:read_link_info(Full) of
                        {error, _} ->
                            Acc1;
                        {ok, Info} ->
                            Type = type_of(Info),
                            Acc2 =
                                case matches_glob(Matcher, Rel) of
                                    true -> [{Rel, Type} | Acc1];
                                    false -> Acc1
                                end,
                            case Type =:= <<"dir">> andalso Depth < MaxDepth of
                                true ->
                                    walk(
                                        Full,
                                        Rel,
                                        Depth + 1,
                                        MaxDepth,
                                        Matcher,
                                        Acc2,
                                        Signal
                                    );
                                false ->
                                    Acc2
                            end
                    end
                end,
                Acc,
                Names
            )
    end.

read_dir_names(DirAbs) ->
    case file:list_dir(DirAbs) of
        {ok, Names} ->
            lists:sort([
                name_binary(Name)
             || Name <- Names
            ]);
        {error, Reason} ->
            erlang:error(
                io_lib:format("could not read directory ~ts: ~p", [
                    DirAbs, Reason
                ])
            )
    end.

name_binary(Name) when is_binary(Name) ->
    Name;
name_binary(Name) ->
    case unicode:characters_to_binary(Name) of
        Bin when is_binary(Bin) -> Bin;
        _ -> <<>>
    end.

type_of(#file_info{type = directory}) -> <<"dir">>;
type_of(#file_info{type = regular}) -> <<"file">>;
type_of(#file_info{type = symlink}) -> <<"symlink">>;
type_of(_Info) -> <<"other">>.

compile_glob(Glob) ->
    Source = binary_to_list(Glob),
    Regex = iolist_to_binary([
        <<"^">>,
        glob_regex(Source),
        <<"$">>
    ]),
    {ok, Compiled} = re:compile(Regex),
    #{
        re => Compiled,
        match_basename => not lists:member($/, Source)
    }.

glob_regex([]) ->
    [];
glob_regex([$*, $*, $/ | Rest]) ->
    ["(?:.*/)?", glob_regex(Rest)];
glob_regex([$*, $* | Rest]) ->
    [".*", glob_regex(Rest)];
glob_regex([$* | Rest]) ->
    ["[^/]*", glob_regex(Rest)];
glob_regex([$? | Rest]) ->
    ["[^/]", glob_regex(Rest)];
glob_regex([$[ | Rest]) ->
    case take_class(Rest, []) of
        {ok, Class, After} ->
            ["[", translate_class(Class), "]", glob_regex(After)];
        error ->
            ["\\[", glob_regex(Rest)]
    end;
glob_regex([Char | Rest]) ->
    [escape_re(Char), glob_regex(Rest)].

take_class([], _Acc) ->
    error;
take_class([$] | Rest], Acc) ->
    {ok, lists:reverse(Acc), Rest};
take_class([Char | Rest], Acc) ->
    take_class(Rest, [Char | Acc]).

translate_class([$! | Rest]) ->
    [$^ | [escape_class(Char) || Char <- Rest]];
translate_class(Class) ->
    [escape_class(Char) || Char <- Class].

escape_class($\\) -> "\\\\";
escape_class($^) -> "\\^";
escape_class($]) -> "\\]";
escape_class(Char) -> [Char].

escape_re(Char) when
    Char =:= $.;
    Char =:= $+;
    Char =:= $(;
    Char =:= $);
    Char =:= $|;
    Char =:= $^;
    Char =:= $$;
    Char =:= ${;
    Char =:= $};
    Char =:= $\\;
    Char =:= $/
->
    [$\\, Char];
escape_re(Char) ->
    [Char].

matches_glob(#{re := Compiled, match_basename := MatchBasename}, Rel) ->
    case re:run(Rel, Compiled, [{capture, none}]) of
        match ->
            true;
        nomatch when MatchBasename ->
            Base = filename:basename(Rel),
            re:run(Base, Compiled, [{capture, none}]) =:= match;
        nomatch ->
            false
    end.

sort_entries(Entries) ->
    lists:sort(
        fun({A, _TypeA}, {B, _TypeB}) -> A =< B end,
        Entries
    ).

join_rel(<<>>, Name) ->
    Name;
join_rel(Prefix, Name) ->
    <<Prefix/binary, "/", Name/binary>>.

display_base(nil, RootAbs) ->
    RootAbs;
display_base(Cwd, RootAbs) ->
    relative_path(Cwd, RootAbs).

relative_path(Cwd, Abs) ->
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

display_entry(<<".">>, Rel) ->
    Rel;
display_entry(Base, Rel) ->
    <<Base/binary, "/", Rel/binary>>.

render(Entries, Total, Limit) ->
    Lines = [
        case Type of
            <<"dir">> -> <<Path/binary, "/">>;
            _ -> Path
        end
     || {Path, Type} <- Entries
    ],
    Body =
        case Lines of
            [] -> <<"(no entries)">>;
            _ -> iolist_to_binary(lists:join(<<"\n">>, Lines))
        end,
    Text =
        case Total > Limit of
            true ->
                <<Body/binary, "\n\n[showing ",
                    (integer_to_binary(Limit))/binary, " of ",
                    (integer_to_binary(Total))/binary, " entries]">>;
            false ->
                Body
        end,
    Details = #{
        <<"total">> => Total,
        <<"shown">> => length(Entries),
        <<"entries">> => [
            #{<<"path">> => Path, <<"type">> => Type}
         || {Path, Type} <- Entries
        ]
    },
    pi_tool:text(Text, [{details, Details}]).

optional_string_arg(Args, Name, Default) ->
    case maps:find(Name, Args) of
        {ok, Value} when is_binary(Value) ->
            Value;
        {ok, _Other} ->
            erlang:error(<<"argument must be a string: ", Name/binary>>);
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
