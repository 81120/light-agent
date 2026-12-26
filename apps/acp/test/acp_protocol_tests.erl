-module(acp_protocol_tests).

-include_lib("eunit/include/eunit.hrl").

parse_and_encode_test() ->
    ?assertEqual(error, acp_protocol:parse_line(<<"not json">>)),
    ?assertEqual(
        {ok, #{<<"a">> => 1}}, acp_protocol:parse_line(<<"{\"a\":1}">>)
    ),
    Bad = <<"bad", 16#FF, "byte">>,
    Encoded = acp_protocol:encode(#{<<"text">> => Bad}),
    {ok, #{<<"text">> := DecodedText}} =
        acp_protocol:parse_line(Encoded),
    ?assertEqual(
        <<"bad", 16#EF, 16#BF, 16#BD, "byte">>, DecodedText
    ).

rpc_envelope_test() ->
    ?assertEqual(
        #{
            <<"jsonrpc">> => <<"2.0">>,
            <<"id">> => 1,
            <<"result">> => #{<<"ok">> => true}
        },
        acp_protocol:rpc_result(1, #{<<"ok">> => true})
    ),
    ErrNoData = acp_protocol:rpc_error(2, -32601, <<"Nope">>, nil),
    ?assertNot(maps:is_key(<<"data">>, maps:get(<<"error">>, ErrNoData))),
    ErrData = acp_protocol:rpc_error(
        3, -32002, <<"Resource not found">>, #{<<"sessionId">> => <<"s">>}
    ),
    ?assertEqual(
        #{<<"sessionId">> => <<"s">>},
        maps:get(<<"data">>, maps:get(<<"error">>, ErrData))
    ),
    ?assertEqual(
        #{
            <<"jsonrpc">> => <<"2.0">>,
            <<"method">> => <<"m">>,
            <<"params">> => #{}
        },
        acp_protocol:rpc_notification(<<"m">>, #{})
    ),
    ?assertEqual(
        #{
            <<"jsonrpc">> => <<"2.0">>,
            <<"id">> => 1,
            <<"method">> => <<"m">>,
            <<"params">> => #{}
        },
        acp_protocol:rpc_request(1, <<"m">>, #{})
    ).

initialize_result_test() ->
    Result = acp_protocol:initialize_result(#{
        name => <<"test-agent">>,
        title => <<"Test Agent">>,
        version => <<"2.0.0">>,
        capabilities => #{
            load_session => true,
            prompt_capabilities => #{image => true},
            mcp_capabilities => #{sse => true},
            session_capabilities => #{<<"fork">> => #{}}
        }
    }),
    ?assertEqual(1, maps:get(<<"protocolVersion">>, Result)),
    ?assertEqual([], maps:get(<<"authMethods">>, Result)),
    Info = maps:get(<<"agentInfo">>, Result),
    ?assertEqual(<<"test-agent">>, maps:get(<<"name">>, Info)),
    ?assertEqual(<<"Test Agent">>, maps:get(<<"title">>, Info)),
    ?assertEqual(<<"2.0.0">>, maps:get(<<"version">>, Info)),
    Caps = maps:get(<<"agentCapabilities">>, Result),
    ?assertEqual(true, maps:get(<<"loadSession">>, Caps)),
    PromptCaps = maps:get(<<"promptCapabilities">>, Caps),
    ?assertEqual(true, maps:get(<<"image">>, PromptCaps)),
    ?assertEqual(false, maps:get(<<"audio">>, PromptCaps)),
    ?assertEqual(false, maps:get(<<"embeddedContext">>, PromptCaps)),
    McpCaps = maps:get(<<"mcpCapabilities">>, Caps),
    ?assertEqual(false, maps:get(<<"http">>, McpCaps)),
    ?assertEqual(true, maps:get(<<"sse">>, McpCaps)),
    ?assertEqual(
        #{<<"fork">> => #{}}, maps:get(<<"sessionCapabilities">>, Caps)
    ),
    Minimal = acp_protocol:initialize_result(#{
        name => <<"min">>, title => <<"Min">>, version => <<"0">>
    }),
    ?assertEqual(
        false,
        maps:get(
            <<"loadSession">>,
            maps:get(<<"agentCapabilities">>, Minimal)
        )
    ).

validate_initialize_test() ->
    Caps = #{
        <<"fs">> => #{
            <<"readTextFile">> => true, <<"writeTextFile">> => false
        },
        <<"terminal">> => true
    },
    ?assertEqual(
        {ok, #{
            protocol_version => 1,
            client_caps => #{
                fs_read => true,
                fs_write => false,
                terminal => true,
                auth_terminal => false,
                elicitation_form => false,
                elicitation_url => false,
                subagents => false,
                compaction => false,
                config_boolean => false,
                notices => false,
                plan => false
            },
            client_info => nil
        }},
        acp_protocol:validate_initialize(#{
            <<"protocolVersion">> => 1,
            <<"clientCapabilities">> => Caps
        })
    ),
    ?assertMatch(
        {ok, #{client_caps := #{fs_read := false}}},
        acp_protocol:validate_initialize(#{
            <<"protocolVersion">> => 1,
            <<"clientCapabilities">> => null
        })
    ),
    ?assertMatch(
        {error, _},
        acp_protocol:validate_initialize(#{
            <<"protocolVersion">> => <<"1">>
        })
    ),
    ?assertMatch(
        {error, _},
        acp_protocol:validate_initialize(#{
            <<"protocolVersion">> => 1,
            <<"clientCapabilities">> => <<"none">>
        })
    ),
    ?assertMatch({error, _}, acp_protocol:validate_initialize([])).

normalize_client_caps_test() ->
    ?assertEqual(
        #{
            fs_read => false,
            fs_write => false,
            terminal => false,
            auth_terminal => false,
            elicitation_form => false,
            elicitation_url => false,
            subagents => false,
            compaction => false,
            config_boolean => false,
            notices => false,
            plan => false
        },
        acp_protocol:normalize_client_caps(not_a_map)
    ),
    ?assertEqual(
        #{
            fs_read => true,
            fs_write => true,
            terminal => true,
            auth_terminal => true,
            elicitation_form => true,
            elicitation_url => true,
            subagents => true,
            compaction => true,
            config_boolean => true,
            notices => true,
            plan => true
        },
        acp_protocol:normalize_client_caps(#{
            <<"fs">> => #{
                <<"readTextFile">> => true, <<"writeTextFile">> => true
            },
            <<"terminal">> => true,
            <<"auth">> => #{<<"terminal">> => true},
            <<"elicitation">> => #{<<"form">> => #{}, <<"url">> => #{}},
            <<"subagents">> => #{},
            <<"session">> => #{
                <<"configOptions">> => #{<<"boolean">> => #{}},
                <<"notices">> => #{},
                <<"compaction">> => #{}
            },
            <<"plan">> => #{}
        })
    ),
    ?assertEqual(
        #{
            fs_read => false,
            fs_write => false,
            terminal => false,
            auth_terminal => false,
            elicitation_form => false,
            elicitation_url => false,
            subagents => false,
            compaction => false,
            config_boolean => false,
            notices => false,
            plan => false
        },
        acp_protocol:normalize_client_caps(#{
            <<"fs">> => #{<<"readTextFile">> => <<"yes">>},
            <<"terminal">> => 1
        })
    ).

validate_new_session_test() ->
    ?assertEqual(
        {ok, #{
            cwd => <<"/tmp">>,
            mcp_servers => [],
            additional_directories => [],
            system_prompt => nil,
            config_options => []
        }},
        acp_protocol:validate_new_session(#{
            <<"cwd">> => <<"/tmp">>, <<"mcpServers">> => []
        })
    ),
    ?assertMatch(
        {error, _},
        acp_protocol:validate_new_session(#{
            <<"cwd">> => <<"relative">>, <<"mcpServers">> => []
        })
    ),
    ?assertMatch(
        {error, _},
        acp_protocol:validate_new_session(#{<<"cwd">> => <<"/tmp">>})
    ),
    ?assertMatch(
        {error, _},
        acp_protocol:validate_new_session(#{
            <<"cwd">> => <<"/tmp">>, <<"mcpServers">> => not_a_list
        })
    ),
    ?assertMatch(
        {error, _},
        acp_protocol:validate_new_session(#{
            <<"cwd">> => <<"/tmp">>, <<"mcpServers">> => [<<"bad">>]
        })
    ),
    ?assertMatch({error, _}, acp_protocol:validate_new_session(#{})).

validate_load_session_test() ->
    ?assertEqual(
        {ok, #{
            session_id => <<"sess_1">>,
            cwd => <<"/tmp">>,
            mcp_servers => [],
            additional_directories => [],
            system_prompt => nil,
            config_options => []
        }},
        acp_protocol:validate_load_session(#{
            <<"sessionId">> => <<"sess_1">>,
            <<"cwd">> => <<"/tmp">>,
            <<"mcpServers">> => []
        })
    ),
    ?assertMatch(
        {error, _},
        acp_protocol:validate_load_session(#{
            <<"cwd">> => <<"/tmp">>, <<"mcpServers">> => []
        })
    ),
    ?assertMatch(
        {error, _},
        acp_protocol:validate_load_session(#{
            <<"sessionId">> => <<>>,
            <<"cwd">> => <<"/tmp">>,
            <<"mcpServers">> => []
        })
    ),
    ?assertMatch(
        {error, _},
        acp_protocol:validate_load_session(#{
            <<"sessionId">> => <<"sess_1">>,
            <<"cwd">> => <<"rel">>,
            <<"mcpServers">> => []
        })
    ),
    ?assertMatch(
        {error, _},
        acp_protocol:validate_load_session(#{
            <<"sessionId">> => <<"sess_1">>,
            <<"cwd">> => <<"/tmp">>
        })
    ).

validate_prompt_test() ->
    ?assertEqual(
        {ok, #{
            session_id => <<"s1">>,
            prompt_text => <<"hello\n\nworld">>,
            blocks => [
                #{<<"type">> => <<"text">>, <<"text">> => <<"hello">>},
                #{<<"type">> => <<"text">>, <<"text">> => <<"world">>}
            ]
        }},
        acp_protocol:validate_prompt(#{
            <<"sessionId">> => <<"s1">>,
            <<"prompt">> => [
                #{<<"type">> => <<"text">>, <<"text">> => <<"hello">>},
                #{<<"type">> => <<"text">>, <<"text">> => <<"world">>}
            ]
        })
    ),
    {ok, #{prompt_text := LinkText}} = acp_protocol:validate_prompt(#{
        <<"sessionId">> => <<"s1">>,
        <<"prompt">> => [
            #{
                <<"type">> => <<"resource_link">>,
                <<"uri">> => <<"file:///tmp/a.erl">>,
                <<"name">> => <<"a.erl">>,
                <<"title">> => <<"A">>,
                <<"mimeType">> => <<"text/plain">>
            }
        ]
    }),
    ?assertNotEqual(nomatch, binary:match(LinkText, <<"a.erl">>)),
    ?assertNotEqual(nomatch, binary:match(LinkText, <<"file:///tmp/a.erl">>)),
    ?assertMatch(
        {error, _},
        acp_protocol:validate_prompt(#{
            <<"sessionId">> => <<"s1">>,
            <<"prompt">> => [#{<<"type">> => <<"image">>}]
        })
    ),
    ?assertMatch(
        {error, _},
        acp_protocol:validate_prompt(#{
            <<"sessionId">> => <<"s1">>,
            <<"prompt">> => [#{<<"type">> => <<"text">>}]
        })
    ),
    ?assertMatch(
        {error, _},
        acp_protocol:validate_prompt(#{
            <<"sessionId">> => <<"s1">>,
            <<"prompt">> => [
                #{<<"type">> => <<"resource_link">>, <<"uri">> => <<"u">>}
            ]
        })
    ),
    ?assertMatch(
        {error, _},
        acp_protocol:validate_prompt(#{
            <<"prompt">> => []
        })
    ).

chunk_content_test() ->
    ?assertEqual(
        #{
            <<"sessionUpdate">> => <<"agent_message_chunk">>,
            <<"content">> => #{<<"type">> => <<"text">>, <<"text">> => <<"hi">>}
        },
        acp_updates:agent_message_chunk(<<"hi">>)
    ),
    ?assertEqual(
        #{
            <<"sessionUpdate">> => <<"agent_thought_chunk">>,
            <<"content">> => #{<<"type">> => <<"text">>, <<"text">> => <<"hm">>}
        },
        acp_updates:agent_thought_chunk(<<"hm">>)
    ),
    ?assertEqual(
        #{
            <<"sessionUpdate">> => <<"user_message_chunk">>,
            <<"content">> => #{<<"type">> => <<"text">>, <<"text">> => <<"q">>}
        },
        acp_updates:user_message_chunk(<<"q">>)
    ).

content_helpers_test() ->
    ?assertEqual(
        #{<<"type">> => <<"text">>, <<"text">> => <<"hello">>},
        acp_protocol:text_content(<<"hello">>)
    ),
    ?assertEqual(
        #{
            <<"type">> => <<"content">>,
            <<"content">> => #{
                <<"type">> => <<"text">>, <<"text">> => <<"hello">>
            }
        },
        acp_protocol:content_block(<<"hello">>)
    ),
    ?assertEqual(
        #{
            <<"type">> => <<"diff">>,
            <<"path">> => <<"/tmp/a">>,
            <<"newText">> => <<"new">>
        },
        acp_protocol:diff_content(<<"/tmp/a">>, <<"new">>)
    ),
    ?assertEqual(
        #{
            <<"type">> => <<"diff">>,
            <<"path">> => <<"/tmp/a">>,
            <<"oldText">> => <<"old">>,
            <<"newText">> => <<"new">>
        },
        acp_protocol:diff_content(<<"/tmp/a">>, <<"new">>, <<"old">>)
    ),
    ?assertEqual(
        #{
            <<"type">> => <<"diff">>,
            <<"path">> => <<"/tmp/a">>,
            <<"newText">> => <<"new">>
        },
        acp_protocol:diff_content(<<"/tmp/a">>, <<"new">>, nil)
    ),
    ?assertEqual(
        <<"/repo/x">>,
        acp_protocol:absolute_path(<<"/repo">>, <<"x">>)
    ),
    ?assertEqual(
        <<"/abs/y">>,
        acp_protocol:absolute_path(<<"/repo">>, <<"/abs/y">>)
    ).

tool_call_helpers_test() ->
    Fields = acp_protocol:tool_call_fields(#{
        title => <<"Read src/a.erl">>,
        name => <<"read_file">>,
        kind => <<"read">>,
        raw_input => #{<<"path">> => <<"src/a.erl">>},
        locations => [#{<<"path">> => <<"/repo/src/a.erl">>}]
    }),
    ?assertEqual(<<"Read src/a.erl">>, maps:get(<<"title">>, Fields)),
    ?assertEqual(<<"read">>, maps:get(<<"kind">>, Fields)),
    ?assertEqual(
        [#{<<"path">> => <<"/repo/src/a.erl">>}],
        maps:get(<<"locations">>, Fields)
    ),
    Minimal = acp_protocol:tool_call_fields(#{title => <<"Default">>}),
    ?assertEqual(<<"Default">>, maps:get(<<"name">>, Minimal)),
    ?assertEqual(<<"other">>, maps:get(<<"kind">>, Minimal)),
    ?assertEqual(#{}, maps:get(<<"rawInput">>, Minimal)),
    ?assertNot(maps:is_key(<<"locations">>, Minimal)),
    Call = acp_protocol:tool_call(<<"tool_1">>, <<"pending">>, Fields),
    ?assertEqual(<<"tool_call">>, maps:get(<<"sessionUpdate">>, Call)),
    ?assertEqual(<<"tool_1">>, maps:get(<<"toolCallId">>, Call)),
    ?assertEqual(<<"pending">>, maps:get(<<"status">>, Call)),
    Update = acp_protocol:tool_call_update(<<"tool_1">>, <<"completed">>),
    ?assertEqual(<<"tool_call_update">>, maps:get(<<"sessionUpdate">>, Update)),
    ?assertEqual(<<"completed">>, maps:get(<<"status">>, Update)),
    WithContent = acp_protocol:tool_call_update(
        <<"tool_1">>,
        <<"completed">>,
        #{<<"content">> => [acp_protocol:content_block(<<"done">>)]}
    ),
    ?assertEqual(
        [acp_protocol:content_block(<<"done">>)],
        maps:get(<<"content">>, WithContent)
    ).

prompt_result_test() ->
    ?assertEqual(
        #{<<"stopReason">> => <<"end_turn">>},
        acp_protocol:prompt_result(end_turn)
    ),
    ?assertEqual(
        #{<<"stopReason">> => <<"max_tokens">>},
        acp_protocol:prompt_result(max_tokens)
    ),
    ?assertEqual(
        #{<<"stopReason">> => <<"max_turn_requests">>},
        acp_protocol:prompt_result(max_turn_requests)
    ),
    ?assertEqual(
        #{<<"stopReason">> => <<"cancelled">>},
        acp_protocol:prompt_result(cancelled)
    ),
    ?assertEqual(
        #{<<"stopReason">> => <<"refusal">>},
        acp_protocol:prompt_result(refusal)
    ).

validate_session_lifecycle_test() ->
    ?assertEqual(
        {ok, #{session_id => <<"s1">>}},
        acp_protocol:validate_session_ref(#{<<"sessionId">> => <<"s1">>})
    ),
    ?assertMatch(
        {error, _}, acp_protocol:validate_session_ref(#{})
    ),
    ?assertEqual(
        {ok, #{cwd => nil, cursor => nil}},
        acp_protocol:validate_list_sessions(#{})
    ),
    ?assertEqual(
        {ok, #{cwd => <<"/tmp">>, cursor => <<"abc">>}},
        acp_protocol:validate_list_sessions(#{
            <<"cwd">> => <<"/tmp">>, <<"cursor">> => <<"abc">>
        })
    ),
    ?assertMatch(
        {error, _},
        acp_protocol:validate_list_sessions(#{<<"cwd">> => <<"rel">>})
    ),
    ?assertMatch(
        {error, _},
        acp_protocol:validate_list_sessions(#{<<"cursor">> => <<>>})
    ),
    ?assertEqual(
        {ok, #{
            cwd => <<"/tmp">>,
            additional_directories => [<<"/shared">>],
            session_id => <<"s1">>
        }},
        acp_protocol:validate_session_options(#{
            <<"cwd">> => <<"/tmp">>,
            <<"additionalDirectories">> => [<<"/shared">>],
            <<"sessionId">> => <<"s1">>
        })
    ),
    ?assertEqual(
        {ok, #{session_id => <<"s1">>, title => <<"My title">>}},
        acp_protocol:validate_set_title(#{
            <<"sessionId">> => <<"s1">>, <<"title">> => <<"My title">>
        })
    ),
    ?assertEqual(
        {ok, #{session_id => <<"s1">>, mode_id => <<"code">>}},
        acp_protocol:validate_set_mode(#{
            <<"sessionId">> => <<"s1">>, <<"modeId">> => <<"code">>
        })
    ),
    ?assertEqual(
        {ok, #{
            session_id => <<"s1">>,
            config_id => <<"mode">>,
            value => <<"code">>,
            type => select
        }},
        acp_protocol:validate_set_config_option(#{
            <<"sessionId">> => <<"s1">>,
            <<"configId">> => <<"mode">>,
            <<"value">> => <<"code">>
        })
    ),
    ?assertMatch(
        {error, _},
        acp_protocol:validate_set_config_option(#{
            <<"sessionId">> => <<"s1">>,
            <<"configId">> => <<"flag">>,
            <<"value">> => true
        })
    ).

session_setup_extras_test() ->
    ?assertEqual(
        {ok, #{
            cwd => <<"/tmp">>,
            mcp_servers => [],
            additional_directories => [<<"/extra">>],
            system_prompt => #{
                mode => <<"override">>,
                content => <<"Be brief.">>
            },
            config_options => [
                #{config_id => <<"mode">>, value => <<"code">>, type => select}
            ]
        }},
        acp_protocol:validate_new_session(#{
            <<"cwd">> => <<"/tmp">>,
            <<"mcpServers">> => [],
            <<"additionalDirectories">> => [<<"/extra">>],
            <<"systemPrompt">> => #{
                <<"mode">> => <<"override">>,
                <<"content">> => [
                    #{<<"type">> => <<"text">>, <<"text">> => <<"Be brief.">>}
                ]
            },
            <<"configOptions">> => [
                #{<<"configId">> => <<"mode">>, <<"value">> => <<"code">>}
            ]
        })
    ),
    ?assertMatch(
        {error, _},
        acp_protocol:validate_new_session(#{
            <<"cwd">> => <<"/tmp">>,
            <<"mcpServers">> => [],
            <<"systemPrompt">> => #{
                <<"mode">> => <<"unknown">>,
                <<"content">> => [
                    #{<<"type">> => <<"text">>, <<"text">> => <<"x">>}
                ]
            }
        })
    ),
    ?assertMatch(
        {error, _},
        acp_protocol:validate_new_session(#{
            <<"cwd">> => <<"/tmp">>,
            <<"mcpServers">> => [],
            <<"additionalDirectories">> => [<<"rel">>]
        })
    ),
    ?assertMatch(
        {error, _},
        acp_protocol:validate_new_session(#{
            <<"cwd">> => <<"/tmp">>,
            <<"mcpServers">> => [],
            <<"configOptions">> => [
                #{<<"configId">> => <<"mode">>, <<"value">> => <<"a">>},
                #{<<"configId">> => <<"mode">>, <<"value">> => <<"b">>}
            ]
        })
    ).

embedded_resource_prompt_test() ->
    {ok, #{prompt_text := Text}} = acp_protocol:validate_prompt(#{
        <<"sessionId">> => <<"s1">>,
        <<"prompt">> => [
            #{
                <<"type">> => <<"resource">>,
                <<"resource">> => #{
                    <<"uri">> => <<"file:///tmp/a.erl">>,
                    <<"mimeType">> => <<"text/plain">>,
                    <<"text">> => <<"content">>
                }
            }
        ]
    }),
    ?assertNotEqual(nomatch, binary:match(Text, <<"file:///tmp/a.erl">>)),
    ?assertNotEqual(nomatch, binary:match(Text, <<"content">>)),
    ?assertMatch(
        {error, _},
        acp_protocol:validate_prompt(#{
            <<"sessionId">> => <<"s1">>,
            <<"prompt">> => [
                #{<<"type">> => <<"resource">>, <<"resource">> => #{}}
            ]
        })
    ).

update_helpers_test() ->
    ?assertEqual(
        #{
            <<"sessionUpdate">> => <<"current_mode_update">>,
            <<"currentModeId">> => <<"code">>
        },
        acp_updates:current_mode_update(<<"code">>)
    ),
    ?assertEqual(
        #{
            <<"sessionUpdate">> => <<"config_option_update">>,
            <<"configOptions">> => []
        },
        acp_updates:config_option_update([])
    ),
    ?assertEqual(
        #{
            <<"sessionUpdate">> => <<"session_info_update">>,
            <<"title">> => <<"t">>
        },
        acp_updates:session_info_update(#{<<"title">> => <<"t">>})
    ),
    ?assertEqual(
        #{
            <<"sessionUpdate">> => <<"usage_update">>,
            <<"used">> => 10,
            <<"size">> => 100
        },
        acp_updates:usage_update(10, 100)
    ),
    ?assertEqual(
        #{
            <<"sessionUpdate">> => <<"notice">>,
            <<"severity">> => <<"info">>,
            <<"title">> => <<"hi">>,
            <<"description">> => <<"there">>
        },
        acp_updates:notice_update(<<"info">>, <<"hi">>, <<"there">>)
    ),
    ?assertEqual(
        #{<<"type">> => <<"terminal">>, <<"terminalId">> => <<"t1">>},
        acp_updates:terminal_content(<<"t1">>)
    ).

auth_and_media_validation_test() ->
    ?assertEqual(
        {ok, #{method_id => <<"login">>}},
        acp_protocol:validate_authenticate(#{<<"methodId">> => <<"login">>})
    ),
    ?assertMatch({error, _}, acp_protocol:validate_authenticate(#{})),
    ?assertEqual({ok, #{}}, acp_protocol:validate_no_params(#{})),
    ?assertMatch({error, _}, acp_protocol:validate_no_params(not_a_map)),
    {ok, #{prompt_text := MediaText}} = acp_protocol:validate_prompt(#{
        <<"sessionId">> => <<"s1">>,
        <<"prompt">> => [
            #{
                <<"type">> => <<"image">>,
                <<"mimeType">> => <<"image/png">>,
                <<"data">> => base64:encode(<<"png">>)
            },
            #{
                <<"type">> => <<"audio">>,
                <<"mimeType">> => <<"audio/wav">>,
                <<"data">> => base64:encode(<<"wav">>)
            }
        ]
    }),
    ?assertNotEqual(nomatch, binary:match(MediaText, <<"image">>)),
    ?assertNotEqual(nomatch, binary:match(MediaText, <<"audio">>)),
    ?assertMatch(
        {error, _},
        acp_protocol:validate_prompt(#{
            <<"sessionId">> => <<"s1">>,
            <<"prompt">> => [
                #{
                    <<"type">> => <<"image">>,
                    <<"mimeType">> => <<"image/png">>,
                    <<"data">> => <<"@@@">>
                }
            ]
        })
    ).

initialize_auth_capabilities_test() ->
    Result = acp_protocol:initialize_result(#{
        name => <<"a">>,
        title => <<"A">>,
        version => <<"1">>,
        capabilities => #{
            auth_logout => true,
            auth_status => true,
            mcp_capabilities => #{http => true}
        }
    }),
    Caps = maps:get(<<"agentCapabilities">>, Result),
    Auth = maps:get(<<"auth">>, Caps),
    ?assertEqual(#{}, maps:get(<<"logout">>, Auth)),
    ?assertEqual(#{}, maps:get(<<"status">>, Auth)),
    ?assertEqual(
        true, maps:get(<<"http">>, maps:get(<<"mcpCapabilities">>, Caps))
    ).

mcp_server_validation_test() ->
    Stdio = #{
        <<"name">> => <<"fs">>,
        <<"command">> => <<"/bin/true">>,
        <<"args">> => [<<"--stdio">>],
        <<"env">> => [#{<<"name">> => <<"A">>, <<"value">> => <<"B">>}]
    },
    Http = #{
        <<"type">> => <<"http">>,
        <<"name">> => <<"api">>,
        <<"url">> => <<"https://example.com/mcp">>,
        <<"headers">> => [
            #{<<"name">> => <<"Authorization">>, <<"value">> => <<"Bearer x">>}
        ]
    },
    ?assertMatch(
        {ok, #{mcp_servers := [Stdio, Http]}},
        acp_protocol:validate_new_session(#{
            <<"cwd">> => <<"/tmp">>,
            <<"mcpServers">> => [Stdio, Http]
        })
    ),
    ?assertMatch(
        {error, _},
        acp_protocol:validate_new_session(#{
            <<"cwd">> => <<"/tmp">>,
            <<"mcpServers">> => [#{<<"name">> => <<"bad">>}]
        })
    ),
    ?assertMatch(
        {error, _},
        acp_protocol:validate_new_session(#{
            <<"cwd">> => <<"/tmp">>,
            <<"mcpServers">> => [#{<<"type">> => <<"http">>}]
        })
    ).

extended_update_helpers_test() ->
    ?assertEqual(
        #{<<"state">> => <<"authenticated">>},
        acp_updates:auth_status_update(#{<<"state">> => <<"authenticated">>})
    ),
    Form = acp_updates:elicitation_form_params(
        <<"s1">>, <<"Pick">>, #{<<"type">> => <<"object">>}
    ),
    ?assertEqual(<<"form">>, maps:get(<<"mode">>, Form)),
    ?assertEqual(<<"s1">>, maps:get(<<"sessionId">>, Form)),
    Url = acp_updates:elicitation_url_params(
        <<"s1">>, <<"e1">>, <<"https://example.com">>, <<"Open">>
    ),
    ?assertEqual(<<"url">>, maps:get(<<"mode">>, Url)),
    Plan = acp_updates:plan_update(<<"p1">>, #{
        <<"type">> => <<"markdown">>, <<"content">> => <<"# Plan">>
    }),
    ?assertEqual(
        <<"plan_update">>, maps:get(<<"sessionUpdate">>, Plan)
    ),
    ?assertEqual(<<"p1">>, maps:get(<<"planId">>, maps:get(<<"plan">>, Plan))),
    ?assertEqual(
        #{<<"sessionUpdate">> => <<"plan_removed">>, <<"planId">> => <<"p1">>},
        acp_updates:plan_removed(<<"p1">>)
    ),
    Compact = acp_updates:compaction_update(<<"c1">>, <<"in_progress">>),
    ?assertEqual(<<"c1">>, maps:get(<<"compactionId">>, Compact)),
    Chunk = acp_updates:compaction_summary_chunk(
        <<"c1">>, acp_protocol:text_content(<<"s">>)
    ),
    ?assertEqual(
        <<"compaction_summary_chunk">>, maps:get(<<"sessionUpdate">>, Chunk)
    ),
    Sub = acp_updates:subagent_update(<<"child">>, #{<<"title">> => <<"C">>}),
    ?assertEqual(<<"child">>, maps:get(<<"sessionId">>, Sub)),
    Msg = acp_updates:session_message(<<"m1">>, #{<<"content">> => []}),
    ?assertEqual(<<"m1">>, maps:get(<<"messageId">>, Msg)),
    MsgChunk = acp_updates:session_message_chunk(
        <<"m1">>, acp_protocol:text_content(<<"x">>)
    ),
    ?assertEqual(<<"m1">>, maps:get(<<"messageId">>, MsgChunk)),
    ?assertEqual(
        #{<<"type">> => <<"session">>, <<"sessionId">> => <<"child">>},
        acp_updates:session_content(<<"child">>)
    ).
