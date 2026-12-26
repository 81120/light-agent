-module(pi_list_files_tests).

-include_lib("eunit/include/eunit.hrl").

temp_dir() ->
    Base =
        case os:getenv("TMPDIR") of
            false -> "/tmp";
            "" -> "/tmp";
            Value -> Value
        end,
    Name =
        "pi_list_files_" ++
            integer_to_list(erlang:system_time(microsecond)) ++ "_" ++
            integer_to_list(erlang:unique_integer([positive])),
    Dir = filename:join(Base, Name),
    ok = filelib:ensure_dir(filename:join(Dir, <<"placeholder">>)),
    list_to_binary(Dir).

setup_tree() ->
    Dir = temp_dir(),
    ok = filelib:ensure_dir(filename:join(Dir, <<"sub/deep/placeholder">>)),
    ok = file:write_file(filename:join(Dir, <<"a.txt">>), <<"a">>),
    ok = file:write_file(filename:join(Dir, <<"b.md">>), <<"b">>),
    ok = file:write_file(filename:join(Dir, <<"sub/c.txt">>), <<"c">>),
    ok = file:write_file(filename:join(Dir, <<"sub/deep/d.erl">>), <<"d">>),
    ok = file:write_file(filename:join(Dir, <<"sub/deep/e.md">>), <<"e">>),
    Dir.

run(Dir, Args) ->
    Tool = pi_list_files:create(Dir),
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

result_paths(Result) ->
    Details = maps:get(details, Result),
    [
        maps:get(<<"path">>, Entry)
     || Entry <- maps:get(<<"entries">>, Details)
    ].

list_entries_test() ->
    Dir = setup_tree(),
    try
        Result = run(Dir, #{}),
        ?assertEqual(false, maps:get(is_error, Result)),
        ?assertEqual(
            <<"a.txt\nb.md\nsub/">>, result_text(Result)
        ),
        ?assertEqual(
            [<<"a.txt">>, <<"b.md">>, <<"sub">>],
            result_paths(Result)
        ),
        Sub = run(Dir, #{<<"path">> => <<"sub">>}),
        ?assertEqual(
            <<"sub/c.txt\nsub/deep/">>, result_text(Sub)
        ),
        ?assertEqual(
            [<<"sub/c.txt">>, <<"sub/deep">>],
            result_paths(Sub)
        ),
        Details = maps:get(details, Result),
        Entries = maps:get(<<"entries">>, Details),
        Types = [
            {maps:get(<<"path">>, E), maps:get(<<"type">>, E)}
         || E <- Entries
        ],
        ?assertEqual(
            [
                {<<"a.txt">>, <<"file">>},
                {<<"b.md">>, <<"file">>},
                {<<"sub">>, <<"dir">>}
            ],
            Types
        )
    after
        file:del_dir_r(Dir)
    end.

glob_test() ->
    Dir = setup_tree(),
    try
        Md = run(Dir, #{<<"glob">> => <<"*.md">>}),
        ?assertEqual(
            [<<"b.md">>, <<"sub/deep/e.md">>], result_paths(Md)
        ),
        Txt = run(Dir, #{<<"glob">> => <<"**/*.txt">>}),
        ?assertEqual(
            [<<"a.txt">>, <<"sub/c.txt">>], result_paths(Txt)
        ),
        Scoped = run(Dir, #{<<"glob">> => <<"sub/**/*.erl">>}),
        ?assertEqual(
            [<<"sub/deep/d.erl">>], result_paths(Scoped)
        ),
        SubTxt = run(Dir, #{
            <<"path">> => <<"sub">>, <<"glob">> => <<"*.txt">>
        }),
        ?assertEqual([<<"sub/c.txt">>], result_paths(SubTxt)),
        All = run(Dir, #{<<"glob">> => <<"**">>, <<"max_depth">> => 1}),
        ?assertEqual(
            [<<"a.txt">>, <<"b.md">>, <<"sub">>], result_paths(All)
        ),
        DeepAll = run(Dir, #{<<"glob">> => <<"**">>}),
        ?assertEqual(
            [
                <<"a.txt">>,
                <<"b.md">>,
                <<"sub">>,
                <<"sub/c.txt">>,
                <<"sub/deep">>,
                <<"sub/deep/d.erl">>,
                <<"sub/deep/e.md">>
            ],
            result_paths(DeepAll)
        )
    after
        file:del_dir_r(Dir)
    end.

limit_and_errors_test() ->
    Dir = setup_tree(),
    try
        Limited = run(Dir, #{<<"limit">> => 1}),
        Text = result_text(Limited),
        ?assertNotEqual(
            nomatch, binary:match(Text, <<"[showing 1 of 3 entries]">>)
        ),
        Details = maps:get(details, Limited),
        ?assertEqual(3, maps:get(<<"total">>, Details)),
        ?assertEqual(1, maps:get(<<"shown">>, Details)),
        Missing = run(Dir, #{<<"path">> => <<"missing">>}),
        ?assertEqual(true, maps:get(is_error, Missing)),
        File = run(Dir, #{<<"path">> => <<"a.txt">>}),
        ?assertEqual(true, maps:get(is_error, File))
    after
        file:del_dir_r(Dir)
    end.
