-module(acp_conn_tests).

-include_lib("eunit/include/eunit.hrl").

flush_lines() ->
    receive
        {acp_line, _} -> flush_lines()
    after 0 ->
        ok
    end.

with_conn(Fun) ->
    with_conn(#{}, Fun).

with_conn(Extra, Fun) ->
    flush_lines(),
    Parent = self(),
    Writer = fun(Line) -> Parent ! {acp_line, Line} end,
    HandlerOpts = maps:merge(#{notify => Parent}, Extra),
    {ok, Conn} = acp:start_link(#{
        writer => Writer,
        handler => acp_test_handler,
        handler_opts => HandlerOpts
    }),
    try
        Fun(Conn)
    after
        _ =
            try
                gen_server:stop(Conn, normal, 2000)
            catch
                _:_ -> ok
            end,
        flush_lines()
    end.

encode(Msg) ->
    acp_protocol:encode(Msg).

send_raw(Conn, Msg) ->
    ok = acp:handle_line(Conn, encode(Msg)).

send_request(Conn, Id, Method, Params) ->
    send_raw(Conn, acp_protocol:rpc_request(Id, Method, Params)).

send_notification(Conn, Method, Params) ->
    send_raw(Conn, acp_protocol:rpc_notification(Method, Params)).

next_message() ->
    receive
        {acp_line, Line} -> json:decode(Line)
    after 3000 ->
        erlang:error(acp_timeout)
    end.

request_result(Conn, Id, Method, Params) ->
    send_request(Conn, Id, Method, Params),
    Msg = next_message(),
    ?assertEqual(Id, maps:get(<<"id">>, Msg)),
    case maps:find(<<"result">>, Msg) of
        {ok, Result} ->
            Result;
        error ->
            erlang:error({rpc_error, Msg})
    end.

request_error(Conn, Id, Method, Params) ->
    send_request(Conn, Id, Method, Params),
    Msg = next_message(),
    ?assertEqual(Id, maps:get(<<"id">>, Msg)),
    maps:get(<<"error">>, Msg).

init_conn(Conn, Caps) ->
    Result = request_result(Conn, 1, <<"initialize">>, #{
        <<"protocolVersion">> => 1,
        <<"clientCapabilities">> => Caps,
        <<"clientInfo">> => #{
            <<"name">> => <<"test-client">>,
            <<"version">> => <<"1.0">>
        }
    }),
    ?assertEqual(1, maps:get(<<"protocolVersion">>, Result)),
    Result.

new_session(Conn, Id, Cwd) ->
    Result = request_result(Conn, Id, <<"session/new">>, #{
        <<"cwd">> => Cwd,
        <<"mcpServers">> => []
    }),
    maps:get(<<"sessionId">>, Result).

send_prompt(Conn, Id, SessionId, Text) ->
    send_request(Conn, Id, <<"session/prompt">>, #{
        <<"sessionId">> => SessionId,
        <<"prompt">> => [#{<<"type">> => <<"text">>, <<"text">> => Text}]
    }).

initialize_and_protocol_errors_test() ->
    with_conn(fun(Conn) ->
        ok = acp:handle_line(Conn, <<"not json">>),
        ParseError = next_message(),
        ?assertEqual(null, maps:get(<<"id">>, ParseError)),
        ?assertEqual(
            -32700,
            maps:get(<<"code">>, maps:get(<<"error">>, ParseError))
        ),
        PreInitError = request_error(
            Conn,
            2,
            <<"session/new">>,
            #{<<"cwd">> => <<"/tmp">>, <<"mcpServers">> => []}
        ),
        ?assertEqual(-32600, maps:get(<<"code">>, PreInitError)),
        InitResult = init_conn(Conn, #{}),
        Info = maps:get(<<"agentInfo">>, InitResult),
        ?assertEqual(<<"test-agent">>, maps:get(<<"name">>, Info)),
        ?assertEqual(<<"Test Agent">>, maps:get(<<"title">>, Info)),
        ?assertEqual(<<"1.0">>, maps:get(<<"version">>, Info)),
        Negotiated = request_result(Conn, 3, <<"initialize">>, #{
            <<"protocolVersion">> => 99,
            <<"clientCapabilities">> => #{}
        }),
        ?assertEqual(1, maps:get(<<"protocolVersion">>, Negotiated)),
        BadVersion = request_error(
            Conn, 4, <<"initialize">>, #{<<"protocolVersion">> => <<"1">>}
        ),
        ?assertEqual(-32602, maps:get(<<"code">>, BadVersion)),
        BadCaps = request_error(
            Conn,
            5,
            <<"initialize">>,
            #{
                <<"protocolVersion">> => 1,
                <<"clientCapabilities">> => <<"none">>
            }
        ),
        ?assertEqual(-32602, maps:get(<<"code">>, BadCaps)),
        BadInfo = request_error(
            Conn,
            6,
            <<"initialize">>,
            #{
                <<"protocolVersion">> => 1,
                <<"clientCapabilities">> => #{},
                <<"clientInfo">> => <<"bad">>
            }
        ),
        ?assertEqual(-32602, maps:get(<<"code">>, BadInfo)),
        Unknown = request_error(Conn, 7, <<"no/such/method">>, #{}),
        ?assertEqual(-32601, maps:get(<<"code">>, Unknown)),
        RelativeCwd = request_error(
            Conn,
            8,
            <<"session/new">>,
            #{<<"cwd">> => <<"relative">>, <<"mcpServers">> => []}
        ),
        ?assertEqual(-32602, maps:get(<<"code">>, RelativeCwd)),
        MissingMcp = request_error(
            Conn, 9, <<"session/new">>, #{<<"cwd">> => <<"/tmp">>}
        ),
        ?assertEqual(-32602, maps:get(<<"code">>, MissingMcp)),
        BadMcp = request_error(
            Conn,
            10,
            <<"session/new">>,
            #{<<"cwd">> => <<"/tmp">>, <<"mcpServers">> => [<<"bad">>]}
        ),
        ?assertEqual(-32602, maps:get(<<"code">>, BadMcp)),
        send_request(Conn, 11, <<"session/prompt">>, #{
            <<"sessionId">> => <<"missing">>,
            <<"prompt">> => [
                #{<<"type">> => <<"text">>, <<"text">> => <<"hi">>}
            ]
        }),
        NotFound = next_message(),
        ?assertEqual(11, maps:get(<<"id">>, NotFound)),
        NFError = maps:get(<<"error">>, NotFound),
        ?assertEqual(-32002, maps:get(<<"code">>, NFError)),
        ?assertEqual(
            #{<<"sessionId">> => <<"missing">>},
            maps:get(<<"data">>, NFError)
        ),
        send_raw(Conn, #{
            <<"jsonrpc">> => <<"2.0">>,
            <<"id">> => true,
            <<"method">> => <<"initialize">>,
            <<"params">> => #{}
        }),
        BadId = next_message(),
        ?assertEqual(null, maps:get(<<"id">>, BadId)),
        ?assertEqual(
            -32600, maps:get(<<"code">>, maps:get(<<"error">>, BadId))
        ),
        send_raw(Conn, #{
            <<"jsonrpc">> => <<"1.0">>,
            <<"id">> => 12,
            <<"method">> => <<"initialize">>,
            <<"params">> => #{}
        }),
        BadJsonRpc = next_message(),
        ?assertEqual(12, maps:get(<<"id">>, BadJsonRpc)),
        ?assertEqual(
            -32600,
            maps:get(<<"code">>, maps:get(<<"error">>, BadJsonRpc))
        ),
        send_notification(Conn, <<"unknown/notification">>, #{}),
        send_raw(Conn, #{
            <<"jsonrpc">> => <<"2.0">>, <<"id">> => 999, <<"result">> => #{}
        }),
        Unknown2 = request_error(Conn, 13, <<"no/such/method">>, #{}),
        ?assertEqual(-32601, maps:get(<<"code">>, Unknown2)),
        send_raw(Conn, [#{<<"jsonrpc">> => <<"2.0">>}]),
        Batch = next_message(),
        ?assertEqual(
            -32600,
            maps:get(<<"code">>, maps:get(<<"error">>, Batch))
        )
    end).

new_session_failure_test() ->
    with_conn(#{new_session_result => {error, boom}}, fun(Conn) ->
        init_conn(Conn, #{}),
        Error = request_error(
            Conn,
            2,
            <<"session/new">>,
            #{<<"cwd">> => <<"/tmp">>, <<"mcpServers">> => []}
        ),
        ?assertEqual(-32603, maps:get(<<"code">>, Error)),
        ?assertEqual(<<"boom">>, maps:get(<<"message">>, Error))
    end).

session_load_replays_history_test() ->
    Updates = [
        acp_updates:user_message_chunk(<<"hello">>),
        acp_updates:agent_message_chunk(<<"hi">>)
    ],
    with_conn(#{load_result => Updates}, fun(Conn) ->
        init_conn(Conn, #{}),
        Params = #{
            <<"sessionId">> => <<"sess_loaded">>,
            <<"cwd">> => <<"/tmp">>,
            <<"mcpServers">> => []
        },
        send_request(Conn, 2, <<"session/load">>, Params),
        User = next_message(),
        ?assertEqual(<<"session/update">>, maps:get(<<"method">>, User)),
        UserParams = maps:get(<<"params">>, User),
        ?assertEqual(<<"sess_loaded">>, maps:get(<<"sessionId">>, UserParams)),
        ?assertEqual(
            acp_updates:user_message_chunk(<<"hello">>),
            maps:get(<<"update">>, UserParams)
        ),
        Agent = next_message(),
        AgentParams = maps:get(<<"params">>, Agent),
        ?assertEqual(
            acp_updates:agent_message_chunk(<<"hi">>),
            maps:get(<<"update">>, AgentParams)
        ),
        Loaded = next_message(),
        ?assertEqual(2, maps:get(<<"id">>, Loaded)),
        ?assertEqual(#{}, maps:get(<<"result">>, Loaded)),
        Active = request_error(Conn, 3, <<"session/load">>, Params),
        ?assertEqual(-32603, maps:get(<<"code">>, Active))
    end).

session_load_errors_test() ->
    with_conn(#{load_result => not_found}, fun(Conn) ->
        init_conn(Conn, #{}),
        Missing = request_error(Conn, 2, <<"session/load">>, #{
            <<"sessionId">> => <<"sess_missing">>,
            <<"cwd">> => <<"/tmp">>,
            <<"mcpServers">> => []
        }),
        ?assertEqual(-32002, maps:get(<<"code">>, Missing)),
        ?assertEqual(
            #{<<"sessionId">> => <<"sess_missing">>},
            maps:get(<<"data">>, Missing)
        ),
        BadParams = request_error(Conn, 3, <<"session/load">>, #{
            <<"cwd">> => <<"/tmp">>, <<"mcpServers">> => []
        }),
        ?assertEqual(-32602, maps:get(<<"code">>, BadParams)),
        BadCwd = request_error(Conn, 4, <<"session/load">>, #{
            <<"sessionId">> => <<"sess_x">>,
            <<"cwd">> => <<"relative">>,
            <<"mcpServers">> => []
        }),
        ?assertEqual(-32602, maps:get(<<"code">>, BadCwd))
    end),
    with_conn(#{load_result => {error, corrupt}}, fun(Conn) ->
        init_conn(Conn, #{}),
        Corrupt = request_error(Conn, 2, <<"session/load">>, #{
            <<"sessionId">> => <<"sess_bad">>,
            <<"cwd">> => <<"/tmp">>,
            <<"mcpServers">> => []
        }),
        ?assertEqual(-32603, maps:get(<<"code">>, Corrupt))
    end).

session_prompt_lifecycle_test() ->
    with_conn(fun(Conn) ->
        init_conn(Conn, #{}),
        SessionId = new_session(Conn, 2, <<"/tmp">>),
        send_prompt(Conn, 3, SessionId, <<"hi">>),
        receive
            {prompt_started, _Pid, 3, <<"hi">>} -> ok
        after 1000 ->
            erlang:error(prompt_not_started)
        end,
        Update = acp_updates:agent_message_chunk(<<"hello">>),
        acp:session_update(Conn, SessionId, Update),
        UpdateMsg = next_message(),
        ?assertEqual(<<"session/update">>, maps:get(<<"method">>, UpdateMsg)),
        ?assertEqual(
            #{<<"sessionId">> => SessionId, <<"update">> => Update},
            maps:get(<<"params">>, UpdateMsg)
        ),
        acp:prompt_done(
            Conn,
            SessionId,
            3,
            {ok, acp_protocol:prompt_result(end_turn)}
        ),
        Reply = next_message(),
        ?assertEqual(3, maps:get(<<"id">>, Reply)),
        ?assertEqual(
            #{<<"stopReason">> => <<"end_turn">>},
            maps:get(<<"result">>, Reply)
        )
    end).

session_prompt_errors_test() ->
    with_conn(#{prompt_mode => busy}, fun(Conn) ->
        init_conn(Conn, #{}),
        SessionId = new_session(Conn, 2, <<"/tmp">>),
        send_prompt(Conn, 3, SessionId, <<"hi">>),
        Busy = next_message(),
        ?assertEqual(3, maps:get(<<"id">>, Busy)),
        BusyError = maps:get(<<"error">>, Busy),
        ?assertEqual(-32603, maps:get(<<"code">>, BusyError)),
        ?assertEqual(
            <<"Session already has an active prompt">>,
            maps:get(<<"message">>, BusyError)
        )
    end),
    with_conn(#{prompt_mode => {error, <<"nope">>}}, fun(Conn) ->
        init_conn(Conn, #{}),
        SessionId = new_session(Conn, 2, <<"/tmp">>),
        send_prompt(Conn, 3, SessionId, <<"hi">>),
        Failed = next_message(),
        ?assertEqual(3, maps:get(<<"id">>, Failed)),
        ?assertEqual(
            <<"nope">>,
            maps:get(
                <<"message">>, maps:get(<<"error">>, Failed)
            )
        )
    end).

client_call_timeout_and_cancel_test() ->
    Parent = self(),
    with_conn(fun(Conn) ->
        spawn_link(fun() ->
            Result = acp:call_client(
                Conn,
                <<"sess_x">>,
                <<"fs/read_text_file">>,
                #{<<"sessionId">> => <<"sess_x">>},
                40
            ),
            Parent ! {timeout_call, Result}
        end),
        Req1 = next_message(),
        ?assertEqual(<<"fs/read_text_file">>, maps:get(<<"method">>, Req1)),
        ReqId1 = maps:get(<<"id">>, Req1),
        CancelNotification = next_message(),
        ?assertEqual(
            <<"$/cancel_request">>,
            maps:get(<<"method">>, CancelNotification)
        ),
        ?assertEqual(
            #{<<"requestId">> => ReqId1},
            maps:get(<<"params">>, CancelNotification)
        ),
        receive
            {timeout_call, {error, timeout}} -> ok
        after 1000 ->
            erlang:error(timeout_call_missing)
        end,
        spawn_link(fun() ->
            Result = acp:call_client(
                Conn,
                <<"sess_x">>,
                <<"fs/read_text_file">>,
                #{},
                5000
            ),
            Parent ! {cancel_call, Result}
        end),
        Req2 = next_message(),
        ReqId2 = maps:get(<<"id">>, Req2),
        send_notification(
            Conn,
            <<"$/cancel_request">>,
            #{<<"requestId">> => ReqId2}
        ),
        receive
            {cancel_call, {error, cancelled}} -> ok
        after 1000 ->
            erlang:error(cancel_call_missing)
        end,
        spawn_link(fun() ->
            Result = acp:call_client(
                Conn,
                <<"sess_x">>,
                <<"fs/write_text_file">>,
                #{},
                5000
            ),
            Parent ! {error_call, Result}
        end),
        Req3 = next_message(),
        ReqId3 = maps:get(<<"id">>, Req3),
        send_raw(Conn, #{
            <<"jsonrpc">> => <<"2.0">>,
            <<"id">> => ReqId3,
            <<"error">> => #{
                <<"code">> => -32000,
                <<"message">> => <<"denied">>
            }
        }),
        receive
            {error_call, {error, {-32000, <<"denied">>}}} -> ok
        after 1000 ->
            erlang:error(error_call_missing)
        end
    end).

session_cancel_pending_requests_test() ->
    Parent = self(),
    with_conn(fun(Conn) ->
        init_conn(Conn, #{}),
        SessionId = new_session(Conn, 2, <<"/tmp">>),
        spawn_link(fun() ->
            Result = acp:call_client(
                Conn,
                SessionId,
                <<"fs/read_text_file">>,
                #{},
                5000
            ),
            Parent ! {session_call_result, Result}
        end),
        Request = next_message(),
        ?assertEqual(<<"fs/read_text_file">>, maps:get(<<"method">>, Request)),
        RequestId = maps:get(<<"id">>, Request),
        send_notification(
            Conn, <<"session/cancel">>, #{<<"sessionId">> => SessionId}
        ),
        receive
            {session_cancelled, _Pid} -> ok
        after 1000 ->
            erlang:error(session_not_cancelled)
        end,
        CancelRequest = next_message(),
        ?assertEqual(
            <<"$/cancel_request">>,
            maps:get(<<"method">>, CancelRequest)
        ),
        ?assertEqual(
            #{<<"requestId">> => RequestId},
            maps:get(<<"params">>, CancelRequest)
        ),
        receive
            {session_call_result, {error, cancelled}} -> ok
        after 1000 ->
            erlang:error(missing_session_call_result)
        end,
        ?assertEqual(
            {error, cancelled},
            acp:call_client(
                Conn, SessionId, <<"fs/write_text_file">>, #{}, 5000
            )
        )
    end).

session_process_exit_test() ->
    with_conn(fun(Conn) ->
        init_conn(Conn, #{}),
        SessionId = new_session(Conn, 2, <<"/tmp">>),
        SessionPid =
            receive
                {session_started, Pid, #{session_id := SessionId}} -> Pid
            after 1000 ->
                erlang:error(session_not_started)
            end,
        send_prompt(Conn, 3, SessionId, <<"work">>),
        receive
            {prompt_started, SessionPid, 3, <<"work">>} -> ok
        after 1000 ->
            erlang:error(prompt_not_started)
        end,
        ok = gen_server:stop(SessionPid, normal, 1000),
        Failed = next_message(),
        ?assertEqual(3, maps:get(<<"id">>, Failed)),
        Error = maps:get(<<"error">>, Failed),
        ?assertEqual(-32603, maps:get(<<"code">>, Error)),
        ?assertEqual(
            <<"Session terminated: normal">>, maps:get(<<"message">>, Error)
        ),
        send_prompt(Conn, 4, SessionId, <<"again">>),
        NotFound = next_message(),
        ?assertEqual(4, maps:get(<<"id">>, NotFound)),
        ?assertEqual(
            -32002,
            maps:get(<<"code">>, maps:get(<<"error">>, NotFound))
        )
    end).

malformed_notifications_test() ->
    with_conn(fun(Conn) ->
        init_conn(Conn, #{}),
        send_notification(Conn, <<"session/cancel">>, #{}),
        send_notification(Conn, <<"session/cancel">>, [
            <<"bad">>
        ]),
        send_notification(Conn, <<"$/cancel_request">>, #{
            <<"requestId">> => <<"missing">>
        }),
        send_notification(Conn, <<"$/cancel_request">>, #{}),
        send_raw(Conn, #{
            <<"jsonrpc">> => <<"2.0">>,
            <<"method">> => <<"session/cancel">>,
            <<"params">> => #{<<"sessionId">> => 123}
        }),
        Unknown = request_error(Conn, 2, <<"no/such/method">>, #{}),
        ?assertEqual(-32601, maps:get(<<"code">>, Unknown))
    end).

auth_methods_and_extensions_test() ->
    with_conn(
        #{
            auth_status => #{
                <<"state">> => <<"authenticated">>,
                <<"accounts">> => [#{<<"label">> => <<"test">>}]
            },
            auth => invalid
        },
        fun(Conn) ->
            init_conn(Conn, #{}),
            Status = request_result(Conn, 2, <<"auth/status">>, #{}),
            ?assertEqual(<<"authenticated">>, maps:get(<<"state">>, Status)),
            ?assertEqual(
                #{},
                request_result(Conn, 3, <<"logout">>, #{})
            ),
            BadAuth = request_error(
                Conn, 4, <<"authenticate">>, #{<<"methodId">> => <<"nope">>}
            ),
            ?assertEqual(-32602, maps:get(<<"code">>, BadAuth)),
            Echo = request_result(
                Conn, 5, <<"_echo">>, #{<<"hello">> => <<"world">>}
            ),
            ?assertEqual(
                #{<<"echo">> => #{<<"hello">> => <<"world">>}}, Echo
            ),
            Unknown = request_error(Conn, 6, <<"_missing">>, #{}),
            ?assertEqual(-32601, maps:get(<<"code">>, Unknown)),
            send_notification(Conn, <<"_note">>, #{<<"n">> => 1}),
            receive
                {extension_note, #{<<"n">> := 1}} -> ok
            after 1000 ->
                erlang:error(missing_extension_notification)
            end
        end
    ),
    with_conn(#{auth => {method, <<"login">>}}, fun(Conn2) ->
        init_conn(Conn2, #{}),
        ?assertEqual(
            #{},
            request_result(
                Conn2, 2, <<"authenticate">>, #{<<"methodId">> => <<"login">>}
            )
        )
    end),
    with_conn(#{auth => require}, fun(Conn3) ->
        init_conn(Conn3, #{}),
        AuthRequired = request_error(
            Conn3, 2, <<"authenticate">>, #{<<"methodId">> => <<"login">>}
        ),
        ?assertEqual(-32000, maps:get(<<"code">>, AuthRequired))
    end).

subagent_updates_and_gating_test() ->
    with_conn(fun(Conn) ->
        init_conn(Conn, #{}),
        SessionId = new_session(Conn, 2, <<"/tmp">>),
        flushee(),
        acp:session_update(
            Conn,
            SessionId,
            acp_updates:subagent_update(<<"child_1">>, #{
                <<"title">> => <<"Child">>
            })
        ),
        receive
            {acp_line, Line} ->
                erlang:error({unexpected_gated_update, Line})
        after 50 ->
            ok
        end
    end),
    with_conn(fun(Conn2) ->
        init_conn(Conn2, #{<<"subagents">> => #{}}),
        SessionId = new_session(Conn2, 2, <<"/tmp">>),
        flushee(),
        acp:session_update(
            Conn2,
            SessionId,
            acp_updates:subagent_update(<<"child_1">>, #{
                <<"title">> => <<"Child">>
            })
        ),
        Announce = next_message(),
        ?assertEqual(
            <<"session/update">>, maps:get(<<"method">>, Announce)
        ),
        AnnounceParams = maps:get(<<"params">>, Announce),
        ?assertEqual(SessionId, maps:get(<<"sessionId">>, AnnounceParams)),
        acp:session_update(
            Conn2,
            <<"child_1">>,
            acp_updates:agent_message_chunk(<<"child text">>)
        ),
        ChildUpdate = next_message(),
        ?assertEqual(
            <<"child_1">>,
            maps:get(<<"sessionId">>, maps:get(<<"params">>, ChildUpdate))
        ),
        ChildPrompt = request_error(Conn2, 3, <<"session/prompt">>, #{
            <<"sessionId">> => <<"child_1">>,
            <<"prompt">> => [
                #{<<"type">> => <<"text">>, <<"text">> => <<"hi">>}
            ]
        }),
        ?assertEqual(-32602, maps:get(<<"code">>, ChildPrompt)),
        ChildClose = request_error(Conn2, 4, <<"session/close">>, #{
            <<"sessionId">> => <<"child_1">>
        }),
        ?assertEqual(-32602, maps:get(<<"code">>, ChildClose))
    end).

flushee() ->
    receive
        {acp_line, _} -> flushee()
    after 0 ->
        ok
    end.

auth_notifications_test() ->
    with_conn(fun(Conn) ->
        init_conn(Conn, #{}),
        ok = acp:auth_status_update(Conn, #{
            <<"state">> => <<"authenticated">>
        }),
        AuthMsg = next_message(),
        ?assertEqual(
            <<"auth/status_update">>, maps:get(<<"method">>, AuthMsg)
        ),
        ?assertEqual(
            <<"authenticated">>,
            maps:get(<<"state">>, maps:get(<<"params">>, AuthMsg))
        ),
        ok = acp:elicitation_complete(Conn, <<"el_1">>),
        CompleteMsg = next_message(),
        ?assertEqual(
            <<"elicitation/complete">>, maps:get(<<"method">>, CompleteMsg)
        ),
        ?assertEqual(
            #{<<"elicitationId">> => <<"el_1">>},
            maps:get(<<"params">>, CompleteMsg)
        )
    end).
