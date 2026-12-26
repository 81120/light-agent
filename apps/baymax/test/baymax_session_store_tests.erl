-module(baymax_session_store_tests).

-include_lib("eunit/include/eunit.hrl").

temp_dir() ->
    Base =
        case os:getenv("TMPDIR") of
            false -> "/tmp";
            "" -> "/tmp";
            Value -> Value
        end,
    Name =
        "baymax_store_" ++
            integer_to_list(erlang:unique_integer([positive])),
    Dir = filename:join(Base, Name),
    ok = file:make_dir(Dir),
    list_to_binary(Dir).

sample_messages() ->
    Call = pi_message:tool_call(
        <<"call_1">>,
        <<"read_file">>,
        #{<<"path">> => <<"a.txt">>},
        nil
    ),
    Usage = (pi_usage:empty())#{
        input_tokens := 10,
        output_tokens := 20,
        total_tokens := 30,
        cost_usd := 0.25,
        reasoning_tokens := 4
    },
    [
        #{type => system, content => <<"system prompt">>, timestamp => 0.0},
        pi_message:user(<<"hello">>, 1.0),
        #{
            type => assistant,
            content => [
                {thinking, <<"thinking">>, <<"sig">>},
                {text, <<"hi">>},
                {tool_call, Call}
            ],
            api => <<"test">>,
            provider => <<"test">>,
            model => <<"test-model">>,
            usage => Usage,
            stop_reason => tool_use,
            error_message => nil,
            timestamp => 2.0
        },
        #{
            type => tool_result,
            tool_call_id => <<"call_1">>,
            tool_name => <<"read_file">>,
            content => [{text, <<"file body">>}],
            details => #{
                <<"path">> => <<"a.txt">>,
                <<"old_text">> => nil,
                <<"bytes">> => 9
            },
            is_error => false,
            timestamp => 3.0,
            duration_ms => 12
        },
        (pi_message:assistant_text(<<"done">>, [{timestamp, 4.0}]))#{
            stop_reason => length,
            error_message => <<"too long">>
        },
        pi_message:custom(<<"note">>, #{<<"n">> => 1}, 5.0)
    ].

roundtrip_save_load_test() ->
    Temp = temp_dir(),
    try
        SessionId = <<"sess_1">>,
        Messages = sample_messages(),
        ?assertEqual(
            ok,
            baymax_session_store:save(
                Temp,
                SessionId,
                #{cwd => <<"/tmp">>, messages => Messages}
            )
        ),
        ?assertMatch(
            {ok, _},
            file:read_file(filename:join(Temp, <<"sess_1.json">>))
        ),
        {ok, Loaded} = baymax_session_store:load(Temp, SessionId),
        ?assertEqual(<<"/tmp">>, maps:get(cwd, Loaded)),
        [User, Assistant, ToolResult, Final, Custom] =
            maps:get(messages, Loaded),
        ?assertEqual(user, maps:get(type, User)),
        ?assertEqual(<<"hello">>, pi_message:text(User)),
        ?assertEqual(1.0, maps:get(timestamp, User)),
        ?assertEqual(assistant, maps:get(type, Assistant)),
        ?assertEqual(tool_use, maps:get(stop_reason, Assistant)),
        ?assertEqual(nil, maps:get(error_message, Assistant)),
        ?assertEqual(30, maps:get(total_tokens, maps:get(usage, Assistant))),
        ?assertEqual(0.25, maps:get(cost_usd, maps:get(usage, Assistant))),
        ?assertEqual(4, maps:get(reasoning_tokens, maps:get(usage, Assistant))),
        ?assertEqual(
            [
                {thinking, <<"thinking">>, <<"sig">>},
                {text, <<"hi">>},
                {tool_call,
                    pi_message:tool_call(
                        <<"call_1">>,
                        <<"read_file">>,
                        #{<<"path">> => <<"a.txt">>},
                        nil
                    )}
            ],
            maps:get(content, Assistant)
        ),
        ?assertEqual(tool_result, maps:get(type, ToolResult)),
        ?assertEqual(<<"call_1">>, maps:get(tool_call_id, ToolResult)),
        ?assertEqual(false, maps:get(is_error, ToolResult)),
        ?assertEqual(12, maps:get(duration_ms, ToolResult)),
        ?assertEqual(
            #{
                <<"path">> => <<"a.txt">>,
                <<"old_text">> => nil,
                <<"bytes">> => 9
            },
            maps:get(details, ToolResult)
        ),
        ?assertEqual(length, maps:get(stop_reason, Final)),
        ?assertEqual(<<"too long">>, maps:get(error_message, Final)),
        ?assertEqual(custom, maps:get(type, Custom)),
        ?assertEqual(<<"note">>, maps:get(kind, Custom)),
        ?assertEqual(#{<<"n">> => 1}, maps:get(payload, Custom))
    after
        file:del_dir_r(Temp)
    end.

missing_and_invalid_test() ->
    Temp = temp_dir(),
    try
        ?assertEqual(
            {error, not_found},
            baymax_session_store:load(Temp, <<"sess_missing">>)
        ),
        ?assertEqual(
            {error, invalid_session_id},
            baymax_session_store:save(
                Temp, <<"../escape">>, #{cwd => <<"/tmp">>, messages => []}
            )
        ),
        ?assertEqual(
            {error, not_found},
            baymax_session_store:load(Temp, <<"../escape">>)
        ),
        ok = file:write_file(
            filename:join(Temp, <<"sess_bad.json">>), <<"not json">>
        ),
        ?assertEqual(
            {error, invalid_session},
            baymax_session_store:load(Temp, <<"sess_bad">>)
        ),
        ok = file:write_file(
            filename:join(Temp, <<"sess_wrong.json">>),
            acp_protocol:encode(#{
                <<"version">> => 2,
                <<"sessionId">> => <<"sess_wrong">>,
                <<"cwd">> => <<"/tmp">>,
                <<"messages">> => []
            })
        ),
        ?assertEqual(
            {error, invalid_session},
            baymax_session_store:load(Temp, <<"sess_wrong">>)
        ),
        ?assertEqual(ok, baymax_session_store:save(false, <<"x">>, #{})),
        ?assertEqual(
            {error, not_found}, baymax_session_store:load(false, <<"x">>)
        )
    after
        file:del_dir_r(Temp)
    end.

default_dir_test() ->
    Dir = baymax_session_store:default_dir(),
    ?assert(is_binary(Dir)),
    ?assertNotEqual(nomatch, binary:match(Dir, <<"baymax">>)).
