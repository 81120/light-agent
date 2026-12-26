-module(pi_search_code_tests).

-include_lib("eunit/include/eunit.hrl").

rg_available() ->
    case os:find_executable("rg") of
        false ->
            filelib:is_regular("/opt/homebrew/bin/rg") orelse
                filelib:is_regular("/usr/local/bin/rg") orelse
                filelib:is_regular("/usr/bin/rg");
        _Path ->
            true
    end.

temp_dir() ->
    Base =
        case os:getenv("TMPDIR") of
            false -> "/tmp";
            "" -> "/tmp";
            Value -> Value
        end,
    Name =
        "pi_search_code_" ++
            integer_to_list(erlang:system_time(microsecond)) ++ "_" ++
            integer_to_list(erlang:unique_integer([positive])),
    Dir = filename:join(Base, Name),
    ok = filelib:ensure_dir(filename:join(Dir, <<"placeholder">>)),
    list_to_binary(Dir).

setup_tree() ->
    Dir = temp_dir(),
    ok = filelib:ensure_dir(filename:join(Dir, <<"src/placeholder">>)),
    ok = filelib:ensure_dir(filename:join(Dir, <<"notes/placeholder">>)),
    ok = file:write_file(
        filename:join(Dir, <<"src/foo.erl">>),
        <<
            "-module(foo).\n"
            "-export([hello/0]).\n"
            "hello() ->\n"
            "    greeting_text().\n"
            "hello_world() ->\n"
            "    ok.\n"
        >>
    ),
    ok = file:write_file(
        filename:join(Dir, <<"notes/bar.txt">>),
        <<
            "hello world\n"
            "Hello Again\n"
            "symbol_target = 1\n"
            "line one\n"
            "line two\n"
            "line three\n"
        >>
    ),
    Dir.

run(Dir, Args) ->
    Tool = pi_search_code:create(Dir),
    Execute = maps:get(execute, Tool),
    Execute(#{
        tool_call_id => <<"call_1">>,
        args => Args,
        signal => pi_signal:create(),
        on_update => fun(_) -> ok end
    }).

result_text(Result) ->
    [{text, Text}] = maps:get(parts, Result),
    Text.

result_matches(Result) ->
    maps:get(<<"matches">>, maps:get(details, Result)).

guard_rg(Fun) ->
    case rg_available() of
        true -> Fun();
        false -> ok
    end.

basic_search_test() ->
    guard_rg(fun() ->
        Dir = setup_tree(),
        try
            Result = run(Dir, #{<<"query">> => <<"hello">>}),
            ?assertEqual(false, maps:get(is_error, Result)),
            Text = result_text(Result),
            ?assertNotEqual(
                nomatch, binary:match(Text, <<"notes/bar.txt:1:">>)
            ),
            ?assertNotEqual(nomatch, binary:match(Text, <<"hello world">>)),
            ?assertNotEqual(nomatch, binary:match(Text, <<"Hello Again">>)),
            ?assertNotEqual(
                nomatch, binary:match(Text, <<"src/foo.erl:2:">>)
            ),
            Matches = result_matches(Result),
            ?assert(length(Matches) >= 4),
            [First | _] = Matches,
            ?assert(is_binary(maps:get(<<"path">>, First))),
            ?assert(is_integer(maps:get(<<"line">>, First))),
            ?assert(is_integer(maps:get(<<"column">>, First))),
            ?assert(is_binary(maps:get(<<"text">>, First))),
            ?assert(is_binary(maps:get(<<"match">>, First))),
            ?assertEqual(
                false,
                maps:get(<<"truncated">>, maps:get(details, Result))
            )
        after
            file:del_dir_r(Dir)
        end
    end).

literal_case_and_whole_word_test() ->
    guard_rg(fun() ->
        Dir = setup_tree(),
        try
            Literal = run(Dir, #{
                <<"query">> => <<"hello() ->">>,
                <<"path">> => <<"src/foo.erl">>,
                <<"literal">> => true
            }),
            ?assertEqual(1, maps:get(<<"count">>, maps:get(details, Literal))),
            ?assertNotEqual(
                nomatch,
                binary:match(result_text(Literal), <<"hello() ->">>)
            ),
            Whole = run(Dir, #{
                <<"query">> => <<"hello">>,
                <<"glob">> => <<"*.erl">>,
                <<"whole_word">> => true
            }),
            ?assertEqual(false, maps:get(is_error, Whole)),
            WholeText = result_text(Whole),
            ?assertEqual(nomatch, binary:match(WholeText, <<"hello_world">>)),
            Smart = run(Dir, #{
                <<"query">> => <<"hello">>,
                <<"glob">> => <<"*.txt">>
            }),
            ?assertEqual(2, maps:get(<<"count">>, maps:get(details, Smart))),
            Sensitive = run(Dir, #{
                <<"query">> => <<"hello">>,
                <<"glob">> => <<"*.txt">>,
                <<"case_sensitive">> => true
            }),
            ?assertEqual(
                1, maps:get(<<"count">>, maps:get(details, Sensitive))
            ),
            ?assertNotEqual(
                nomatch,
                binary:match(result_text(Sensitive), <<"hello world">>)
            ),
            ?assertEqual(
                nomatch,
                binary:match(result_text(Sensitive), <<"Hello Again">>)
            )
        after
            file:del_dir_r(Dir)
        end
    end).

filters_limit_and_errors_test() ->
    guard_rg(fun() ->
        Dir = setup_tree(),
        try
            Globs = run(Dir, #{
                <<"query">> => <<"hello">>,
                <<"glob">> => <<"*.erl">>
            }),
            ?assertEqual(false, maps:get(is_error, Globs)),
            ?assertEqual(
                nomatch,
                binary:match(result_text(Globs), <<"bar.txt">>)
            ),
            Type = run(Dir, #{
                <<"query">> => <<"hello">>,
                <<"type">> => <<"txt">>
            }),
            ?assertEqual(false, maps:get(is_error, Type)),
            TypeText = result_text(Type),
            ?assertNotEqual(nomatch, binary:match(TypeText, <<"bar.txt">>)),
            ?assertEqual(nomatch, binary:match(TypeText, <<"foo.erl">>)),
            Limited = run(Dir, #{
                <<"query">> => <<"line">>,
                <<"path">> => <<"notes/bar.txt">>,
                <<"limit">> => 2
            }),
            LimitedDetails = maps:get(details, Limited),
            ?assertEqual(2, maps:get(<<"count">>, LimitedDetails)),
            ?assertEqual(true, maps:get(<<"truncated">>, LimitedDetails)),
            ?assertNotEqual(
                nomatch,
                binary:match(result_text(Limited), <<"results truncated">>)
            ),
            NoMatch = run(Dir, #{<<"query">> => <<"no_such_token_xyz">>}),
            ?assertEqual(<<"(no matches)">>, result_text(NoMatch)),
            ?assertEqual(
                0, maps:get(<<"count">>, maps:get(details, NoMatch))
            ),
            Missing = run(Dir, #{
                <<"query">> => <<"hello">>,
                <<"path">> => <<"missing">>
            }),
            ?assertEqual(true, maps:get(is_error, Missing)),
            BadRegex = run(Dir, #{<<"query">> => <<"(">>}),
            ?assertEqual(true, maps:get(is_error, BadRegex)),
            Tool = pi_search_code:create(Dir),
            Execute = maps:get(execute, Tool),
            Signal = pi_signal:create(),
            ok = pi_signal:abort(Signal),
            Aborted = Execute(#{
                tool_call_id => <<"call_2">>,
                args => #{<<"query">> => <<"hello">>},
                signal => Signal,
                on_update => fun(_) -> ok end
            }),
            ?assertEqual(true, maps:get(is_error, Aborted))
        after
            file:del_dir_r(Dir)
        end
    end).
