-module(baymax_acp_format_tests).

-include_lib("eunit/include/eunit.hrl").

initialize_result_test() ->
    Result = baymax_acp_handler:initialize_result(),
    ?assertEqual(1, maps:get(<<"protocolVersion">>, Result)),
    ?assertEqual([], maps:get(<<"authMethods">>, Result)),
    Info = maps:get(<<"agentInfo">>, Result),
    ?assertEqual(<<"baymax">>, maps:get(<<"name">>, Info)),
    ?assertEqual(<<"Baymax">>, maps:get(<<"title">>, Info)),
    ?assertEqual(baymax:version(), maps:get(<<"version">>, Info)),
    Caps = maps:get(<<"agentCapabilities">>, Result),
    ?assertEqual(true, maps:get(<<"loadSession">>, Caps)),
    PromptCaps = maps:get(<<"promptCapabilities">>, Caps),
    ?assertEqual(true, maps:get(<<"image">>, PromptCaps)),
    ?assertEqual(true, maps:get(<<"audio">>, PromptCaps)),
    ?assertEqual(true, maps:get(<<"embeddedContext">>, PromptCaps)),
    McpCaps = maps:get(<<"mcpCapabilities">>, Caps),
    ?assertEqual(true, maps:get(<<"http">>, McpCaps)),
    ?assertEqual(false, maps:get(<<"sse">>, McpCaps)),
    AuthCaps = maps:get(<<"auth">>, Caps),
    ?assertEqual(#{}, maps:get(<<"status">>, AuthCaps)),
    SessionCaps = maps:get(<<"sessionCapabilities">>, Caps),
    ?assertEqual(#{}, maps:get(<<"list">>, SessionCaps)),
    ?assertEqual(#{}, maps:get(<<"delete">>, SessionCaps)),
    ?assertEqual(#{}, maps:get(<<"resume">>, SessionCaps)),
    ?assertEqual(#{}, maps:get(<<"close">>, SessionCaps)).

tool_call_fields_test() ->
    Read = baymax_acp_format:tool_call_fields(
        <<"read_file">>, #{<<"path">> => <<"src/a.erl">>}, <<"/repo">>
    ),
    ?assertEqual(<<"Read src/a.erl">>, maps:get(<<"title">>, Read)),
    ?assertEqual(<<"read">>, maps:get(<<"kind">>, Read)),
    ?assertEqual(
        [#{<<"path">> => <<"/repo/src/a.erl">>}],
        maps:get(<<"locations">>, Read)
    ),
    Write = baymax_acp_format:tool_call_fields(
        <<"write_file">>, #{<<"path">> => <<"/abs/a">>}, <<"/repo">>
    ),
    ?assertEqual(<<"edit">>, maps:get(<<"kind">>, Write)),
    ?assertEqual(
        [#{<<"path">> => <<"/abs/a">>}], maps:get(<<"locations">>, Write)
    ),
    Bash = baymax_acp_format:tool_call_fields(
        <<"bash">>, #{<<"command">> => <<"ls">>}, <<"/repo">>
    ),
    ?assertEqual(<<"execute">>, maps:get(<<"kind">>, Bash)),
    ?assertEqual(<<"Run: ls">>, maps:get(<<"title">>, Bash)),
    ?assertNot(maps:is_key(<<"locations">>, Bash)),
    Search = baymax_acp_format:tool_call_fields(
        <<"web_search">>, #{<<"query">> => <<"erlang">>}, <<"/repo">>
    ),
    ?assertEqual(<<"search">>, maps:get(<<"kind">>, Search)),
    Other = baymax_acp_format:tool_call_fields(
        <<"other">>, not_a_map, <<"/repo">>
    ),
    ?assertEqual(<<"other">>, maps:get(<<"kind">>, Other)),
    ?assertEqual(<<"Use other">>, maps:get(<<"title">>, Other)),
    ?assertEqual(not_a_map, maps:get(<<"rawInput">>, Other)).

tool_result_content_test() ->
    TextResult = pi_tool:text(<<"hello">>),
    ?assertEqual(
        [
            #{
                <<"type">> => <<"content">>,
                <<"content">> => #{
                    <<"type">> => <<"text">>, <<"text">> => <<"hello">>
                }
            }
        ],
        baymax_acp_format:tool_result_content(TextResult)
    ),
    Diff = pi_tool:text(<<"wrote">>, [
        {details, #{
            <<"absolute_path">> => <<"/tmp/a">>,
            <<"old_text">> => <<"old">>,
            <<"new_text">> => <<"new">>
        }}
    ]),
    ?assertEqual(
        [
            #{
                <<"type">> => <<"diff">>,
                <<"path">> => <<"/tmp/a">>,
                <<"oldText">> => <<"old">>,
                <<"newText">> => <<"new">>
            }
        ],
        baymax_acp_format:tool_result_content(Diff)
    ),
    NewFile = pi_tool:text(<<"wrote">>, [
        {details, #{
            <<"absolute_path">> => <<"/tmp/b">>, <<"new_text">> => <<"x">>
        }}
    ]),
    ?assertEqual(
        [
            #{
                <<"type">> => <<"diff">>,
                <<"path">> => <<"/tmp/b">>,
                <<"newText">> => <<"x">>
            }
        ],
        baymax_acp_format:tool_result_content(NewFile)
    ),
    ?assertEqual([], baymax_acp_format:tool_result_content(not_a_map)).

history_updates_test() ->
    Call = pi_message:tool_call(
        <<"call_1">>, <<"read_file">>, #{<<"path">> => <<"a.txt">>}, nil
    ),
    Messages = [
        pi_message:user(<<"question">>, 1.0),
        (pi_message:assistant_text(<<>>))#{
            content => [
                {thinking, <<"plan">>, nil},
                {tool_call, Call}
            ],
            timestamp => 2.0
        },
        #{
            type => tool_result,
            tool_call_id => <<"call_1">>,
            tool_name => <<"read_file">>,
            content => [{text, <<"file body">>}],
            details => #{<<"path">> => <<"a.txt">>},
            is_error => false,
            timestamp => 3.0,
            duration_ms => 5
        },
        pi_message:assistant_text(<<"answer">>, [{timestamp, 4.0}]),
        #{type => system, content => <<"sys">>, timestamp => 0.0}
    ],
    Updates = baymax_acp_format:history_updates(Messages, <<"/repo">>),
    ?assertEqual(
        [
            <<"user_message_chunk">>,
            <<"agent_thought_chunk">>,
            <<"tool_call">>,
            <<"tool_call_update">>,
            <<"agent_message_chunk">>
        ],
        [maps:get(<<"sessionUpdate">>, Update) || Update <- Updates]
    ),
    [User, Thought, ToolCall, ToolUpdate, Answer] = Updates,
    ?assertEqual(
        <<"question">>,
        maps:get(<<"text">>, maps:get(<<"content">>, User))
    ),
    ?assertEqual(<<"user_1">>, maps:get(<<"messageId">>, User)),
    ?assertEqual(
        <<"plan">>,
        maps:get(<<"text">>, maps:get(<<"content">>, Thought))
    ),
    ?assertEqual(<<"agent_2">>, maps:get(<<"messageId">>, Thought)),
    ?assertEqual(<<"tool_1">>, maps:get(<<"toolCallId">>, ToolCall)),
    ?assertEqual(<<"pending">>, maps:get(<<"status">>, ToolCall)),
    ?assertEqual(<<"read">>, maps:get(<<"kind">>, ToolCall)),
    ?assertEqual(<<"tool_1">>, maps:get(<<"toolCallId">>, ToolUpdate)),
    ?assertEqual(<<"completed">>, maps:get(<<"status">>, ToolUpdate)),
    ?assertEqual(
        <<"answer">>,
        maps:get(<<"text">>, maps:get(<<"content">>, Answer))
    ),
    ?assertEqual(<<"agent_3">>, maps:get(<<"messageId">>, Answer)),
    Failed = baymax_acp_format:history_updates(
        [
            (pi_message:assistant_text(<<>>))#{
                content => [
                    {tool_call,
                        pi_message:tool_call(
                            <<"call_9">>, <<"bash">>, #{}, nil
                        )}
                ]
            },
            #{
                type => tool_result,
                tool_call_id => <<"call_9">>,
                tool_name => <<"bash">>,
                content => [{text, <<"boom">>}],
                details => nil,
                is_error => true,
                timestamp => 1.0,
                duration_ms => 2
            }
        ],
        <<"/repo">>
    ),
    ?assertEqual(
        [
            <<"tool_call">>,
            <<"tool_call_update">>
        ],
        [maps:get(<<"sessionUpdate">>, Update) || Update <- Failed]
    ),
    ?assertEqual(
        <<"failed">>,
        maps:get(<<"status">>, lists:last(Failed))
    ).
