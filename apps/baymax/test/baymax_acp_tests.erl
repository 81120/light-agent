-module(baymax_acp_tests).

-include_lib("eunit/include/eunit.hrl").

model() ->
    #{
        model_id => <<"test-model">>,
        model_name => <<"Test Model">>,
        provider => <<"test">>,
        api => <<"test">>,
        base_url => <<>>,
        context_window => 0,
        max_tokens => 0
    }.

assistant(Model, Content, StopReason) ->
    #{
        type => assistant,
        content => Content,
        api => maps:get(api, Model),
        provider => maps:get(provider, Model),
        model => maps:get(model_id, Model),
        usage => pi_usage:empty(),
        stop_reason => StopReason,
        error_message => nil,
        timestamp => pi_message:now()
    }.

error_assistant(Model, StopReason, Message) ->
    (assistant(Model, [], StopReason))#{error_message := Message}.

static_fn(Message) ->
    fun(_Model, _Context, _Options, _Emit) -> Message end.

dummy_provider() ->
    {model(), static_fn(assistant(model(), [], stop))}.

scripted(Steps) ->
    Pid = spawn_link(fun() ->
        script_loop(#{steps => Steps, next_id => 0})
    end),
    Fun = fun(Model, Context, Options, Emit) ->
        script_call(Pid, {stream, Model, Context, Options, Emit})
    end,
    {Pid, Fun}.

script_call(Pid, Request) ->
    Ref = erlang:monitor(process, Pid),
    Pid ! {call, self(), Ref, Request},
    receive
        {reply, Ref, Reply} ->
            erlang:demonitor(Ref, [flush]),
            Reply;
        {'DOWN', Ref, process, Pid, Reason} ->
            erlang:error({provider_down, Reason})
    after 5000 ->
        erlang:error(provider_timeout)
    end.

script_loop(State) ->
    receive
        {call, From, Ref, {stream, Model, _Context, Options, Emit}} ->
            {Message, State1} = script_step(Model, Options, Emit, State),
            From ! {reply, Ref, Message},
            script_loop(State1);
        stop ->
            ok
    after 60000 ->
        ok
    end.

script_step(Model, Options, Emit, State) ->
    Signal = maps:get(signal, Options),
    case pi_signal:aborted(Signal) of
        true ->
            Message = assistant(Model, [], aborted),
            Emit({assistant_error, aborted, Message}),
            {Message, State};
        false ->
            case maps:get(steps, State) of
                [] ->
                    Message = error_assistant(
                        Model, error, <<"Script exhausted">>
                    ),
                    {Message, State};
                [Step | Rest] ->
                    {Message, State1} = run_step(Step, Model, Emit, State),
                    {Message, State1#{steps := Rest}}
            end
    end.

run_step({say, Text}, Model, Emit, State) ->
    Base = assistant(Model, [{text, <<>>}], stop),
    Emit({assistant_start, Base}),
    Emit({text_start, 0, Base}),
    Partial = assistant(Model, [{text, Text}], stop),
    Emit({text_delta, 0, Text, Partial}),
    Emit({text_end, 0, Text, Partial}),
    Emit({assistant_done, stop, Partial}),
    {Partial, State};
run_step({call_tools, Calls}, Model, Emit, State) ->
    Emit({assistant_start, assistant(Model, [], stop)}),
    NextId0 = maps:get(next_id, State),
    {Content, NextId} = lists:foldl(
        fun({Name, Args}, {Acc, Id}) ->
            Id1 = Id + 1,
            Call = pi_message:tool_call(
                <<"call_", (integer_to_binary(Id1))/binary>>,
                Name,
                Args,
                nil
            ),
            Index = length(Acc),
            Placeholder = assistant(
                Model, Acc ++ [{tool_call, Call#{arguments := #{}}}], stop
            ),
            Emit({toolcall_start, Index, Placeholder}),
            Acc1 = Acc ++ [{tool_call, Call}],
            Emit({toolcall_end, Index, Call, assistant(Model, Acc1, stop)}),
            {Acc1, Id1}
        end,
        {[], NextId0},
        Calls
    ),
    Final = assistant(Model, Content, tool_use),
    Emit({assistant_done, tool_use, Final}),
    {Final, State#{next_id := NextId}};
run_step({length_tools, Calls}, Model, _Emit, State) ->
    NextId0 = maps:get(next_id, State),
    {Content, NextId} = lists:foldl(
        fun({Name, Args}, {Acc, Id}) ->
            Id1 = Id + 1,
            Call = pi_message:tool_call(
                <<"call_", (integer_to_binary(Id1))/binary>>,
                Name,
                Args,
                nil
            ),
            {Acc ++ [{tool_call, Call}], Id1}
        end,
        {[], NextId0},
        Calls
    ),
    {assistant(Model, Content, length), State#{next_id := NextId}};
run_step({fail, Text}, Model, _Emit, State) ->
    {error_assistant(Model, error, Text), State};
run_step(cancel, Model, _Emit, State) ->
    {assistant(Model, [], aborted), State}.

with_conn(Provider, Fun) ->
    with_conn(Provider, #{}, Fun).

flush_lines() ->
    receive
        {acp_line, _} -> flush_lines()
    after 0 ->
        ok
    end.

with_conn(Provider, Extra, Fun) ->
    {ok, _} = application:ensure_all_started(agent_core),
    flush_lines(),
    Parent = self(),
    Writer = fun(Line) -> Parent ! {acp_line, Line} end,
    HandlerOpts = maps:merge(#{provider => Provider}, Extra),
    {ok, Conn} = acp:start_link(#{
        writer => Writer,
        handler => baymax_acp_handler,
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

with_scripted(Steps, Fun) ->
    with_scripted(Steps, #{}, Fun).

with_scripted(Steps, Extra, Fun) ->
    {Pid, StreamFn} = scripted(Steps),
    try
        with_conn({model(), StreamFn}, Extra, Fun)
    after
        Pid ! stop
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

next_session_cast() ->
    receive
        {'$gen_cast', {session_update, _SessionId, Update}} -> Update
    after 1000 ->
        erlang:error(session_cast_timeout)
    end.

request_result(Conn, Id, Method, Params) ->
    send_request(Conn, Id, Method, Params),
    case await_response(Id, result) of
        {ok, Result} ->
            Result;
        {error, Msg} ->
            erlang:error({rpc_error, Msg})
    end.

request_error(Conn, Id, Method, Params) ->
    send_request(Conn, Id, Method, Params),
    case await_response(Id, error) of
        {error, Msg} ->
            maps:get(<<"error">>, Msg);
        {ok, Result} ->
            erlang:error({unexpected_result, Result})
    end.

await_response(Id, Kind) ->
    Msg = next_message(),
    case maps:find(<<"id">>, Msg) of
        {ok, Id} ->
            case {Kind, maps:find(<<"result">>, Msg)} of
                {result, {ok, Result}} -> {ok, Result};
                {error, error} -> {error, Msg};
                _ -> erlang:error({rpc_error, Msg})
            end;
        error ->
            await_response(Id, Kind)
    end.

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

temp_dir() ->
    Base =
        case os:getenv("TMPDIR") of
            false -> "/tmp";
            "" -> "/tmp";
            Value -> Value
        end,
    Name =
        "baymax_acp_" ++
            integer_to_list(erlang:unique_integer([positive])),
    Dir = filename:join(Base, Name),
    ok = file:make_dir(Dir),
    list_to_binary(Dir).

send_prompt(Conn, Id, SessionId, Text) ->
    send_request(Conn, Id, <<"session/prompt">>, #{
        <<"sessionId">> => SessionId,
        <<"prompt">> => [#{<<"type">> => <<"text">>, <<"text">> => Text}]
    }).

no_handler() ->
    fun(_ReqId, Method, _Params, _Acc) ->
        erlang:error({unexpected_client_request, Method})
    end.

reply_client(Conn, ReqId, Result) when is_map(Result) ->
    send_raw(Conn, #{
        <<"jsonrpc">> => <<"2.0">>,
        <<"id">> => ReqId,
        <<"result">> => Result
    });
reply_client(Conn, ReqId, {error, Code, Message, Data}) ->
    send_raw(
        Conn,
        acp_protocol:rpc_error(
            ReqId, Code, Message, Data
        )
    ).

await_prompt(Conn, Id, Handler, Acc) ->
    receive
        {acp_line, Line} ->
            Msg = json:decode(Line),
            handle_prompt_message(Conn, Id, Handler, Msg, Acc)
    after 5000 ->
        erlang:error({prompt_timeout, lists:reverse(Acc)})
    end.

handle_prompt_message(
    _Conn,
    Id,
    _Handler,
    #{<<"id">> := Id, <<"result">> := Result},
    Acc
) ->
    {ok, Result, lists:reverse(Acc)};
handle_prompt_message(
    _Conn,
    Id,
    _Handler,
    #{<<"id">> := Id, <<"error">> := Error},
    Acc
) ->
    {error, Error, lists:reverse(Acc)};
handle_prompt_message(
    Conn,
    Id,
    Handler,
    #{<<"id">> := ReqId, <<"method">> := Method} = Msg,
    Acc
) ->
    Params = maps:get(<<"params">>, Msg, #{}),
    {Reply, Acc1} = Handler(ReqId, Method, Params, Acc),
    reply_client(Conn, ReqId, Reply),
    await_prompt(Conn, Id, Handler, Acc1);
handle_prompt_message(
    Conn,
    Id,
    Handler,
    #{<<"method">> := <<"session/update">>, <<"params">> := Params},
    Acc
) ->
    SessionId = maps:get(<<"sessionId">>, Params),
    Update = maps:get(<<"update">>, Params),
    await_prompt(
        Conn, Id, Handler, [{update, SessionId, Update} | Acc]
    );
handle_prompt_message(
    Conn,
    Id,
    Handler,
    #{<<"method">> := <<"$/cancel_request">>, <<"params">> := Params},
    Acc
) ->
    await_prompt(Conn, Id, Handler, [{cancel_request, Params} | Acc]);
handle_prompt_message(Conn, Id, Handler, Msg, Acc) ->
    await_prompt(Conn, Id, Handler, [{other, Msg} | Acc]).

updates(Acc) ->
    [Update || {update, _SessionId, Update} <- Acc].

updates_of_type(Updates, Type) ->
    [
        Update
     || #{<<"sessionUpdate">> := UpdateType} = Update <- Updates,
        UpdateType =:= Type
    ].

joined_text(Updates, Type) ->
    iolist_to_binary([
        maps:get(<<"text">>, maps:get(<<"content">>, Update))
     || #{<<"sessionUpdate">> := UpdateType} = Update <- Updates,
        UpdateType =:= Type
    ]).

update_text(Update) ->
    Content = maps:get(<<"content">>, Update, []),
    iolist_to_binary([
        maps:get(<<"text">>, maps:get(<<"content">>, Item))
     || #{
            <<"type">> := <<"content">>,
            <<"content">> := #{<<"type">> := <<"text">>}
        } = Item <- Content
    ]).

permissions(Acc) ->
    [Params || {perm, Params} <- Acc].

find_tool_call(Updates, Name) ->
    [
        Update
     || #{
            <<"sessionUpdate">> := <<"tool_call">>,
            <<"name">> := CallName
        } = Update <- Updates,
        CallName =:= Name
    ].

completed_tool_update(Updates, ToolCallId) ->
    [
        Update
     || #{
            <<"sessionUpdate">> := <<"tool_call_update">>,
            <<"toolCallId">> := Id,
            <<"status">> := <<"completed">>
        } = Update <- Updates,
        Id =:= ToolCallId
    ].

prompt_text_test() ->
    Temp = temp_dir(),
    try
        with_scripted([{say, <<"hello world">>}], fun(Conn) ->
            init_conn(Conn, #{}),
            SessionId = new_session(Conn, 2, Temp),
            SessionId2 = new_session(Conn, 3, Temp),
            ?assertNotEqual(SessionId, SessionId2),
            send_prompt(Conn, 4, SessionId, <<"hi">>),
            {ok, Result, Acc} = await_prompt(
                Conn, 4, no_handler(), []
            ),
            ?assertEqual(#{<<"stopReason">> => <<"end_turn">>}, Result),
            Updates = updates(Acc),
            ?assertEqual(
                <<"hello world">>,
                joined_text(Updates, <<"agent_message_chunk">>)
            ),
            ?assertEqual(
                [],
                updates_of_type(Updates, <<"agent_thought_chunk">>)
            ),
            ?assertEqual(
                [SessionId],
                lists:usort([
                    Sid
                 || {update, Sid, U} <- Acc,
                    maps:get(<<"sessionUpdate">>, U, nil) =/=
                        <<"available_commands_update">>
                ])
            )
        end)
    after
        file:del_dir_r(Temp)
    end.

prompt_thinking_and_fallback_test() ->
    Thought = <<"hmm">>,
    Text = <<"whole answer">>,
    StreamFn = fun(Model, _Context, _Options, Emit) ->
        Base = assistant(Model, [], stop),
        Emit({assistant_start, Base}),
        ThoughtPartial = assistant(Model, [{thinking, Thought, nil}], stop),
        Emit({thinking_start, 0, ThoughtPartial}),
        Emit({thinking_delta, 0, Thought, ThoughtPartial}),
        Emit({thinking_end, 0, Thought, ThoughtPartial}),
        Final = assistant(
            Model, [{thinking, Thought, nil}, {text, Text}], stop
        ),
        Emit({assistant_done, stop, Final}),
        Final
    end,
    with_conn({model(), StreamFn}, fun(Conn) ->
        init_conn(Conn, #{}),
        SessionId = new_session(Conn, 2, <<"/tmp">>),
        send_prompt(Conn, 3, SessionId, <<"think">>),
        {ok, Result, Acc} = await_prompt(Conn, 3, no_handler(), []),
        ?assertEqual(#{<<"stopReason">> => <<"end_turn">>}, Result),
        Updates = updates(Acc),
        ?assertEqual(
            Thought, joined_text(Updates, <<"agent_thought_chunk">>)
        ),
        ?assertEqual(
            Text, joined_text(Updates, <<"agent_message_chunk">>)
        ),
        ?assertEqual(
            1, length(updates_of_type(Updates, <<"agent_thought_chunk">>))
        ),
        ?assertEqual(
            1, length(updates_of_type(Updates, <<"agent_message_chunk">>))
        )
    end).

prompt_max_tokens_test() ->
    Message = assistant(model(), [], length),
    with_conn({model(), static_fn(Message)}, fun(Conn) ->
        init_conn(Conn, #{}),
        SessionId = new_session(Conn, 2, <<"/tmp">>),
        send_prompt(Conn, 3, SessionId, <<"long">>),
        {ok, Result, _Acc} = await_prompt(Conn, 3, no_handler(), []),
        ?assertEqual(#{<<"stopReason">> => <<"max_tokens">>}, Result)
    end).

prompt_error_recovery_test() ->
    with_scripted(
        [{fail, <<"provider exploded">>}, {say, <<"recovered">>}],
        fun(Conn) ->
            init_conn(Conn, #{}),
            SessionId = new_session(Conn, 2, <<"/tmp">>),
            send_prompt(Conn, 3, SessionId, <<"fail">>),
            {error, Error, _Acc} = await_prompt(
                Conn, 3, no_handler(), []
            ),
            ?assertEqual(-32603, maps:get(<<"code">>, Error)),
            ?assertEqual(
                <<"provider exploded">>, maps:get(<<"message">>, Error)
            ),
            send_prompt(Conn, 4, SessionId, <<"retry">>),
            {ok, Result, Acc} = await_prompt(
                Conn, 4, no_handler(), []
            ),
            ?assertEqual(#{<<"stopReason">> => <<"end_turn">>}, Result),
            ?assertEqual(
                <<"recovered">>,
                joined_text(updates(Acc), <<"agent_message_chunk">>)
            )
        end
    ).

prompt_max_turns_test() ->
    with_scripted(
        [
            {call_tools, [
                {<<"read_file">>, #{
                    <<"path">> => <<"__baymax_acp_missing_file__">>
                }}
            ]}
        ],
        #{max_turns => 1},
        fun(Conn) ->
            init_conn(Conn, #{}),
            SessionId = new_session(Conn, 2, <<"/tmp">>),
            send_prompt(Conn, 3, SessionId, <<"loop">>),
            {ok, Result, _Acc} = await_prompt(
                Conn, 3, no_handler(), []
            ),
            ?assertEqual(
                #{<<"stopReason">> => <<"max_turn_requests">>}, Result
            )
        end
    ).

client_fs_and_permission_test() ->
    Temp = temp_dir(),
    try
        Caps = #{
            <<"fs">> => #{
                <<"readTextFile">> => true,
                <<"writeTextFile">> => true
            }
        },
        Steps = [
            {call_tools, [
                {<<"read_file">>, #{<<"path">> => <<"foo.txt">>}},
                {<<"write_file">>, #{
                    <<"path">> => <<"new.txt">>,
                    <<"content">> => <<"hello">>
                }}
            ]},
            {say, <<"done">>}
        ],
        with_scripted(Steps, fun(Conn) ->
            init_conn(Conn, Caps),
            SessionId = new_session(Conn, 2, Temp),
            Handler = fun client_handle/4,
            send_prompt(Conn, 3, SessionId, <<"read and write">>),
            {ok, Result, Acc} = await_prompt(
                Conn, 3, Handler, []
            ),
            ?assertEqual(#{<<"stopReason">> => <<"end_turn">>}, Result),
            Updates = updates(Acc),
            ?assertEqual(
                <<"done">>,
                joined_text(Updates, <<"agent_message_chunk">>)
            ),
            [ReadCall] = find_tool_call(Updates, <<"read_file">>),
            [WriteCall] = find_tool_call(Updates, <<"write_file">>),
            ?assertEqual(<<"Read foo.txt">>, maps:get(<<"title">>, ReadCall)),
            ?assertEqual(<<"read">>, maps:get(<<"kind">>, ReadCall)),
            ?assertEqual(
                [#{<<"path">> => filename:join(Temp, <<"foo.txt">>)}],
                maps:get(<<"locations">>, ReadCall)
            ),
            ?assertEqual(
                <<"Write new.txt">>, maps:get(<<"title">>, WriteCall)
            ),
            ?assertEqual(<<"edit">>, maps:get(<<"kind">>, WriteCall)),
            ReadId = maps:get(<<"toolCallId">>, ReadCall),
            WriteId = maps:get(<<"toolCallId">>, WriteCall),
            [ReadDone] = completed_tool_update(Updates, ReadId),
            ?assertEqual(<<"file content">>, update_text(ReadDone)),
            [WriteDone] = completed_tool_update(Updates, WriteId),
            ?assertEqual(
                [
                    #{
                        <<"type">> => <<"diff">>,
                        <<"path">> => filename:join(Temp, <<"new.txt">>),
                        <<"newText">> => <<"hello">>
                    }
                ],
                maps:get(<<"content">>, WriteDone)
            ),
            ReadCalls = [P || {fs_read, P} <- Acc],
            ?assertEqual(2, length(ReadCalls)),
            ?assert(
                lists:any(
                    fun(P) ->
                        maps:get(<<"path">>, P) =:=
                            filename:join(Temp, <<"foo.txt">>)
                    end,
                    ReadCalls
                )
            ),
            [WriteParams] = [P || {fs_write, P} <- Acc],
            ?assertEqual(
                filename:join(Temp, <<"new.txt">>),
                maps:get(<<"path">>, WriteParams)
            ),
            ?assertEqual(<<"hello">>, maps:get(<<"content">>, WriteParams)),
            Perms = permissions(Acc),
            ?assertEqual(1, length(Perms)),
            [Perm] = Perms,
            ?assertEqual(SessionId, maps:get(<<"sessionId">>, Perm)),
            ToolCall = maps:get(<<"toolCall">>, Perm),
            ?assertEqual(WriteId, maps:get(<<"toolCallId">>, ToolCall)),
            ?assertEqual(
                <<"Write new.txt">>, maps:get(<<"title">>, ToolCall)
            ),
            ?assertEqual(<<"edit">>, maps:get(<<"kind">>, ToolCall)),
            ?assertEqual(<<"pending">>, maps:get(<<"status">>, ToolCall)),
            Kinds = [
                maps:get(<<"kind">>, Option)
             || Option <- maps:get(<<"options">>, Perm)
            ],
            ?assertEqual([<<"allow_once">>, <<"reject_once">>], Kinds),
            ?assertEqual(
                [],
                [
                    {update, Sid, U}
                 || {update, Sid, U} <- Acc, Sid =/= SessionId
                ]
            ),
            ?assertEqual(
                {error, enoent},
                file:read_file(filename:join(Temp, <<"new.txt">>))
            )
        end)
    after
        file:del_dir_r(Temp)
    end.

client_handle(_ReqId, <<"session/request_permission">>, Params, Acc) ->
    Reply = #{
        <<"outcome">> => #{
            <<"outcome">> => <<"selected">>,
            <<"optionId">> => <<"allow_once">>
        }
    },
    {Reply, [{perm, Params} | Acc]};
client_handle(_ReqId, <<"fs/read_text_file">>, Params, Acc) ->
    Path = maps:get(<<"path">>, Params),
    Entry = [{fs_read, Params} | Acc],
    case filename:basename(Path) of
        <<"foo.txt">> ->
            {#{<<"content">> => <<"file content">>}, Entry};
        _ ->
            {{error, -32002, <<"Resource not found">>, nil}, Entry}
    end;
client_handle(_ReqId, <<"fs/write_text_file">>, Params, Acc) ->
    {#{}, [{fs_write, Params} | Acc]};
client_handle(_ReqId, Method, _Params, _Acc) ->
    erlang:error({unexpected_client_request, Method}).

permission_denied_and_local_fallback_test() ->
    Temp = temp_dir(),
    try
        ok = file:write_file(
            filename:join(Temp, <<"local.txt">>), <<"local data">>
        ),
        Steps = [
            {call_tools, [
                {<<"read_file">>, #{<<"path">> => <<"local.txt">>}},
                {<<"write_file">>, #{
                    <<"path">> => <<"blocked.txt">>,
                    <<"content">> => <<"nope">>
                }}
            ]},
            {say, <<"after deny">>},
            {call_tools, [
                {<<"write_file">>, #{
                    <<"path">> => <<"allowed.txt">>,
                    <<"content">> => <<"yes">>
                }}
            ]},
            {say, <<"after allow">>}
        ],
        with_scripted(Steps, fun(Conn) ->
            init_conn(Conn, #{}),
            SessionId = new_session(Conn, 2, Temp),
            Deny = fun(_ReqId, Method, Params, Acc) ->
                permission_only(
                    Method, Params, Acc, <<"reject_once">>
                )
            end,
            send_prompt(Conn, 3, SessionId, <<"try write">>),
            {ok, DeniedResult, DeniedAcc} = await_prompt(
                Conn, 3, Deny, []
            ),
            ?assertEqual(
                #{<<"stopReason">> => <<"end_turn">>}, DeniedResult
            ),
            DeniedUpdates = updates(DeniedAcc),
            ?assertEqual(
                <<"after deny">>,
                joined_text(DeniedUpdates, <<"agent_message_chunk">>)
            ),
            [ReadCall] = find_tool_call(DeniedUpdates, <<"read_file">>),
            ReadDone = completed_tool_update(
                DeniedUpdates, maps:get(<<"toolCallId">>, ReadCall)
            ),
            ?assertEqual(1, length(ReadDone)),
            ?assertEqual(<<"local data">>, update_text(hd(ReadDone))),
            [BlockedCall] = find_tool_call(DeniedUpdates, <<"write_file">>),
            BlockedId = maps:get(<<"toolCallId">>, BlockedCall),
            Failed = [
                U
             || #{
                    <<"sessionUpdate">> := <<"tool_call_update">>,
                    <<"toolCallId">> := Id,
                    <<"status">> := <<"failed">>
                } = U <- DeniedUpdates,
                Id =:= BlockedId
            ],
            ?assertEqual(1, length(Failed)),
            ?assertNotEqual(
                nomatch,
                binary:match(
                    update_text(hd(Failed)),
                    <<"Permission denied by user">>
                )
            ),
            ?assertEqual(
                {error, enoent},
                file:read_file(filename:join(Temp, <<"blocked.txt">>))
            ),
            DeniedPerms = permissions(DeniedAcc),
            ?assertEqual(1, length(DeniedPerms)),
            ?assertEqual(
                <<"Write blocked.txt">>,
                maps:get(
                    <<"title">>,
                    maps:get(<<"toolCall">>, hd(DeniedPerms))
                )
            ),
            Allow = fun(_ReqId, Method, Params, Acc) ->
                permission_only(
                    Method, Params, Acc, <<"allow_once">>
                )
            end,
            send_prompt(Conn, 4, SessionId, <<"allow write">>),
            {ok, AllowedResult, AllowedAcc} = await_prompt(
                Conn, 4, Allow, []
            ),
            ?assertEqual(
                #{<<"stopReason">> => <<"end_turn">>}, AllowedResult
            ),
            AllowedUpdates = updates(AllowedAcc),
            ?assertEqual(
                <<"after allow">>,
                joined_text(AllowedUpdates, <<"agent_message_chunk">>)
            ),
            [AllowedCall] = find_tool_call(
                AllowedUpdates, <<"write_file">>
            ),
            AllowedDone = completed_tool_update(
                AllowedUpdates, maps:get(<<"toolCallId">>, AllowedCall)
            ),
            ?assertEqual(1, length(AllowedDone)),
            ?assertEqual(
                [
                    #{
                        <<"type">> => <<"diff">>,
                        <<"path">> => filename:join(
                            Temp, <<"allowed.txt">>
                        ),
                        <<"newText">> => <<"yes">>
                    }
                ],
                maps:get(<<"content">>, hd(AllowedDone))
            ),
            ?assertEqual(
                {ok, <<"yes">>},
                file:read_file(filename:join(Temp, <<"allowed.txt">>))
            )
        end)
    after
        file:del_dir_r(Temp)
    end.

permission_only(<<"session/request_permission">>, Params, Acc, OptionId) ->
    Reply = #{
        <<"outcome">> => #{
            <<"outcome">> => <<"selected">>,
            <<"optionId">> => OptionId
        }
    },
    {Reply, [{perm, Params} | Acc]};
permission_only(Method, _Params, _Acc, _OptionId) ->
    erlang:error({unexpected_client_request, Method}).

bash_permission_test() ->
    Temp = temp_dir(),
    try
        Steps = [
            {call_tools, [
                {<<"bash">>, #{<<"command">> => <<"printf hi">>}}
            ]},
            {say, <<"done">>}
        ],
        with_scripted(Steps, fun(Conn) ->
            init_conn(Conn, #{}),
            SessionId = new_session(Conn, 2, Temp),
            Allow = fun(_ReqId, Method, Params, Acc) ->
                permission_only(
                    Method, Params, Acc, <<"allow_once">>
                )
            end,
            send_prompt(Conn, 3, SessionId, <<"run">>),
            {ok, Result, Acc} = await_prompt(
                Conn, 3, Allow, []
            ),
            ?assertEqual(#{<<"stopReason">> => <<"end_turn">>}, Result),
            Updates = updates(Acc),
            [BashCall] = find_tool_call(Updates, <<"bash">>),
            ?assertEqual(<<"Run: printf hi">>, maps:get(<<"title">>, BashCall)),
            ?assertEqual(<<"execute">>, maps:get(<<"kind">>, BashCall)),
            BashId = maps:get(<<"toolCallId">>, BashCall),
            [BashDone] = completed_tool_update(Updates, BashId),
            ?assertEqual(<<"hi">>, update_text(BashDone)),
            [Perm] = permissions(Acc),
            ToolCall = maps:get(<<"toolCall">>, Perm),
            ?assertEqual(<<"execute">>, maps:get(<<"kind">>, ToolCall)),
            ?assertEqual(<<"Run: printf hi">>, maps:get(<<"title">>, ToolCall))
        end)
    after
        file:del_dir_r(Temp)
    end.

cancel_during_permission_test() ->
    Temp = temp_dir(),
    try
        Steps = [
            {call_tools, [
                {<<"write_file">>, #{
                    <<"path">> => <<"cancel.txt">>,
                    <<"content">> => <<"nope">>
                }}
            ]},
            {say, <<"new prompt">>}
        ],
        with_scripted(Steps, fun(Conn) ->
            init_conn(Conn, #{}),
            SessionId = new_session(Conn, 2, Temp),
            Handler = fun
                (ReqId, <<"session/request_permission">>, _Params, Acc) ->
                    send_notification(
                        Conn,
                        <<"session/cancel">>,
                        #{<<"sessionId">> => SessionId}
                    ),
                    Reply = #{
                        <<"outcome">> => #{<<"outcome">> => <<"cancelled">>}
                    },
                    {Reply, [{perm_id, ReqId} | Acc]};
                (_ReqId, Method, _Params, _Acc) ->
                    erlang:error({unexpected_client_request, Method})
            end,
            send_prompt(Conn, 3, SessionId, <<"write">>),
            {ok, Result, Acc} = await_prompt(
                Conn, 3, Handler, []
            ),
            ?assertEqual(#{<<"stopReason">> => <<"cancelled">>}, Result),
            [{perm_id, PermissionId}] = [E || {perm_id, _} = E <- Acc],
            CancelRequests = [
                Params
             || {cancel_request, Params} <- Acc
            ],
            ?assertEqual(1, length(CancelRequests)),
            ?assertEqual(
                PermissionId,
                maps:get(<<"requestId">>, hd(CancelRequests))
            ),
            Updates = updates(Acc),
            [WriteCall] = find_tool_call(Updates, <<"write_file">>),
            WriteId = maps:get(<<"toolCallId">>, WriteCall),
            Failed = [
                U
             || #{
                    <<"sessionUpdate">> := <<"tool_call_update">>,
                    <<"toolCallId">> := Id,
                    <<"status">> := <<"failed">>
                } = U <- Updates,
                Id =:= WriteId
            ],
            ?assertEqual(1, length(Failed)),
            ?assertNotEqual(
                nomatch,
                binary:match(
                    update_text(hd(Failed)), <<"Operation aborted">>
                )
            ),
            ?assertEqual(
                {error, enoent},
                file:read_file(filename:join(Temp, <<"cancel.txt">>))
            ),
            send_prompt(Conn, 4, SessionId, <<"again">>),
            {ok, NextResult, NextAcc} = await_prompt(
                Conn, 4, no_handler(), []
            ),
            ?assertEqual(
                #{<<"stopReason">> => <<"end_turn">>}, NextResult
            ),
            ?assertEqual(
                <<"new prompt">>,
                joined_text(updates(NextAcc), <<"agent_message_chunk">>)
            )
        end)
    after
        file:del_dir_r(Temp)
    end.

cancel_during_generation_test() ->
    Parent = self(),
    StreamFn = fun(Model, _Context, Options, Emit) ->
        Signal = maps:get(signal, Options),
        Emit({assistant_start, assistant(Model, [], stop)}),
        Parent ! {provider_started, self()},
        wait_aborted(Signal, Model, Emit)
    end,
    with_conn({model(), StreamFn}, fun(Conn) ->
        init_conn(Conn, #{}),
        SessionId = new_session(Conn, 2, <<"/tmp">>),
        send_prompt(Conn, 3, SessionId, <<"wait">>),
        receive
            {provider_started, _Pid} -> ok
        after 2000 ->
            erlang:error(provider_not_started)
        end,
        send_notification(
            Conn, <<"session/cancel">>, #{<<"sessionId">> => SessionId}
        ),
        {ok, Result, _Acc} = await_prompt(Conn, 3, no_handler(), []),
        ?assertEqual(#{<<"stopReason">> => <<"cancelled">>}, Result)
    end).

wait_aborted(Signal, Model, Emit) ->
    case pi_signal:aborted(Signal) of
        true ->
            Message = error_assistant(
                Model, aborted, <<"Operation aborted">>
            ),
            Emit({assistant_error, aborted, Message}),
            Message;
        false ->
            timer:sleep(2),
            wait_aborted(Signal, Model, Emit)
    end.

prompt_sessions_and_blocks_test() ->
    EchoFn = fun(Model, Context, _Options, _Emit) ->
        Texts = [
            Text
         || #{type := user, content := Parts} <- maps:get(
                messages, Context
            ),
            {text, Text} <- Parts,
            is_binary(Text)
        ],
        Reply = iolist_to_binary(lists:join(<<"|">>, Texts)),
        assistant(Model, [{text, Reply}], stop)
    end,
    with_conn({model(), EchoFn}, fun(Conn) ->
        init_conn(Conn, #{}),
        Session1 = new_session(Conn, 2, <<"/tmp">>),
        Session2 = new_session(Conn, 3, <<"/tmp">>),
        ?assertNotEqual(Session1, Session2),
        send_request(Conn, 4, <<"session/prompt">>, #{
            <<"sessionId">> => Session1,
            <<"prompt">> => [
                #{
                    <<"type">> => <<"resource_link">>,
                    <<"uri">> => <<"file:///tmp/a.erl">>,
                    <<"name">> => <<"a.erl">>,
                    <<"title">> => <<"A">>
                },
                #{<<"type">> => <<"text">>, <<"text">> => <<"check this">>}
            ]
        }),
        {ok, Result1, Acc1} = await_prompt(Conn, 4, no_handler(), []),
        ?assertEqual(#{<<"stopReason">> => <<"end_turn">>}, Result1),
        Reply1 = joined_text(updates(Acc1), <<"agent_message_chunk">>),
        ?assertNotEqual(
            nomatch, binary:match(Reply1, <<"file:///tmp/a.erl">>)
        ),
        ?assertNotEqual(nomatch, binary:match(Reply1, <<"check this">>)),
        send_prompt(Conn, 5, Session2, <<"second">>),
        {ok, Result2, Acc2} = await_prompt(Conn, 5, no_handler(), []),
        ?assertEqual(#{<<"stopReason">> => <<"end_turn">>}, Result2),
        ?assertEqual(
            <<"second">>,
            joined_text(updates(Acc2), <<"agent_message_chunk">>)
        ),
        send_prompt(Conn, 6, Session1, <<"again">>),
        {ok, Result3, Acc3} = await_prompt(Conn, 6, no_handler(), []),
        ?assertEqual(#{<<"stopReason">> => <<"end_turn">>}, Result3),
        Reply3 = joined_text(updates(Acc3), <<"agent_message_chunk">>),
        ?assertNotEqual(nomatch, binary:match(Reply3, <<"check this">>)),
        ?assertNotEqual(nomatch, binary:match(Reply3, <<"again">>)),
        ?assertEqual(nomatch, binary:match(Reply3, <<"second">>))
    end).

prompt_busy_test() ->
    Parent = self(),
    StreamFn = fun(Model, _Context, Options, Emit) ->
        Signal = maps:get(signal, Options),
        Emit({assistant_start, assistant(Model, [], stop)}),
        Parent ! {busy_provider_started, self()},
        wait_aborted(Signal, Model, Emit)
    end,
    with_conn({model(), StreamFn}, fun(Conn) ->
        init_conn(Conn, #{}),
        SessionId = new_session(Conn, 2, <<"/tmp">>),
        send_prompt(Conn, 3, SessionId, <<"wait">>),
        receive
            {busy_provider_started, _Pid} -> ok
        after 2000 ->
            erlang:error(provider_not_started)
        end,
        send_prompt(Conn, 4, SessionId, <<"also">>),
        {error, Busy, _} = await_prompt(Conn, 4, no_handler(), []),
        ?assertEqual(-32603, maps:get(<<"code">>, Busy)),
        send_notification(
            Conn, <<"session/cancel">>, #{<<"sessionId">> => SessionId}
        ),
        {ok, Result, _Acc} = await_prompt(Conn, 3, no_handler(), []),
        ?assertEqual(#{<<"stopReason">> => <<"cancelled">>}, Result)
    end).

permission_invalid_option_test() ->
    Temp = temp_dir(),
    try
        Steps = [
            {call_tools, [
                {<<"write_file">>, #{
                    <<"path">> => <<"blocked.txt">>,
                    <<"content">> => <<"nope">>
                }}
            ]},
            {say, <<"done">>}
        ],
        with_scripted(Steps, fun(Conn) ->
            init_conn(Conn, #{}),
            SessionId = new_session(Conn, 2, Temp),
            Handler = fun(_ReqId, Method, Params, Acc) ->
                permission_only(
                    Method, Params, Acc, <<"allow_always">>
                )
            end,
            send_prompt(Conn, 3, SessionId, <<"write">>),
            {ok, Result, Acc} = await_prompt(Conn, 3, Handler, []),
            ?assertEqual(#{<<"stopReason">> => <<"end_turn">>}, Result),
            Updates = updates(Acc),
            [Call] = find_tool_call(Updates, <<"write_file">>),
            Failed = [
                U
             || #{
                    <<"sessionUpdate">> := <<"tool_call_update">>,
                    <<"toolCallId">> := Id,
                    <<"status">> := <<"failed">>
                } = U <- Updates,
                Id =:= maps:get(<<"toolCallId">>, Call)
            ],
            ?assertEqual(1, length(Failed)),
            ?assertEqual(
                {error, enoent},
                file:read_file(filename:join(Temp, <<"blocked.txt">>))
            )
        end)
    after
        file:del_dir_r(Temp)
    end.

tool_errors_and_truncation_test() ->
    Temp = temp_dir(),
    try
        Steps = [
            {call_tools, [
                {<<"read_file">>, #{}},
                {<<"no_such_tool">>, #{}}
            ]},
            {length_tools, [
                {<<"read_file">>, #{<<"path">> => <<"x.txt">>}}
            ]},
            {say, <<"after truncated">>}
        ],
        with_scripted(Steps, fun(Conn) ->
            init_conn(Conn, #{}),
            SessionId = new_session(Conn, 2, Temp),
            send_prompt(Conn, 3, SessionId, <<"tools">>),
            {ok, Result, Acc} = await_prompt(
                Conn, 3, no_handler(), []
            ),
            ?assertEqual(#{<<"stopReason">> => <<"end_turn">>}, Result),
            Updates = updates(Acc),
            ?assertEqual(
                <<"after truncated">>,
                joined_text(Updates, <<"agent_message_chunk">>)
            ),
            ToolCalls = updates_of_type(Updates, <<"tool_call">>),
            ?assertEqual(3, length(ToolCalls)),
            Failed = [
                U
             || #{
                    <<"sessionUpdate">> := <<"tool_call_update">>,
                    <<"status">> := <<"failed">>
                } = U <- Updates
            ],
            ?assertEqual(3, length(Failed)),
            Texts = [update_text(U) || U <- Failed],
            ?assert(
                lists:any(
                    fun(T) ->
                        binary:match(T, <<"not found">>) =/= nomatch
                    end,
                    Texts
                )
            ),
            ?assert(
                lists:any(
                    fun(T) ->
                        binary:match(T, <<"not executed">>) =/= nomatch
                    end,
                    Texts
                )
            )
        end)
    after
        file:del_dir_r(Temp)
    end.

session_terminate_fails_pending_tools_test() ->
    PrevTrap = process_flag(trap_exit, true),
    try
        {ok, Session} = baymax_acp_session:start_link(#{
            session_id => <<"sess_term">>,
            cwd => <<"/tmp">>,
            conn => self(),
            client_caps => acp_protocol:normalize_client_caps(#{}),
            provider => dummy_provider()
        }),
        Session !
            {agent_event,
                {tool_execution_start, <<"call_1">>, <<"read_file">>, #{
                    <<"path">> => <<"a.txt">>
                }}},
        _ = next_session_cast(),
        _ = next_session_cast(),
        ok = gen_server:stop(Session, normal, 2000),
        Failed = next_session_cast(),
        ?assertEqual(
            <<"tool_call_update">>,
            maps:get(<<"sessionUpdate">>, Failed)
        ),
        ?assertEqual(<<"failed">>, maps:get(<<"status">>, Failed)),
        receive
            {'EXIT', Session, normal} -> ok
        after 1000 ->
            erlang:error(missing_session_exit)
        end
    after
        process_flag(trap_exit, PrevTrap)
    end.

session_load_replays_history_and_continues_test() ->
    Temp = temp_dir(),
    Store = temp_dir(),
    Parent = self(),
    try
        ok = file:write_file(
            filename:join(Temp, <<"note.txt">>), <<"hello note">>
        ),
        Steps = [
            {call_tools, [
                {<<"read_file">>, #{<<"path">> => <<"note.txt">>}}
            ]},
            {say, <<"first answer">>}
        ],
        with_scripted(Steps, #{store_dir => Store}, fun(Conn) ->
            init_conn(Conn, #{}),
            SessionId = new_session(Conn, 2, Temp),
            send_prompt(Conn, 3, SessionId, <<"first question">>),
            {ok, Result, Acc} = await_prompt(
                Conn, 3, no_handler(), []
            ),
            ?assertEqual(
                #{<<"stopReason">> => <<"end_turn">>}, Result
            ),
            ?assertEqual(
                <<"first answer">>,
                joined_text(updates(Acc), <<"agent_message_chunk">>)
            ),
            Parent ! {saved_session, SessionId}
        end),
        SessionId =
            receive
                {saved_session, Id} -> Id
            after 1000 ->
                erlang:error(missing_saved_session)
            end,
        Capture = fun(_Model, Context, _Options, _Emit) ->
            Parent ! {seen_context, maps:get(messages, Context)},
            assistant(model(), [{text, <<"continued answer">>}], stop)
        end,
        with_conn({model(), Capture}, #{store_dir => Store}, fun(Conn2) ->
            init_conn(Conn2, #{}),
            send_request(Conn2, 2, <<"session/load">>, #{
                <<"sessionId">> => SessionId,
                <<"cwd">> => Temp,
                <<"mcpServers">> => []
            }),
            {ok, Loaded, LoadAcc} = await_prompt(
                Conn2, 2, no_handler(), []
            ),
            ?assertMatch(
                #{
                    <<"modes">> := #{<<"currentModeId">> := <<"ask">>},
                    <<"configOptions">> := [#{<<"id">> := <<"mode">>}]
                },
                Loaded
            ),
            LoadUpdates = updates(LoadAcc),
            ?assertEqual(
                <<"first question">>,
                joined_text(LoadUpdates, <<"user_message_chunk">>)
            ),
            ?assertEqual(
                <<"first answer">>,
                joined_text(LoadUpdates, <<"agent_message_chunk">>)
            ),
            [ReadCall] = find_tool_call(LoadUpdates, <<"read_file">>),
            ToolCallId = maps:get(<<"toolCallId">>, ReadCall),
            [ReadDone] = completed_tool_update(LoadUpdates, ToolCallId),
            ?assertEqual(<<"hello note">>, update_text(ReadDone)),
            send_prompt(Conn2, 3, SessionId, <<"second question">>),
            {ok, Result2, Acc2} = await_prompt(
                Conn2, 3, no_handler(), []
            ),
            ?assertEqual(
                #{<<"stopReason">> => <<"end_turn">>}, Result2
            ),
            ?assertEqual(
                <<"continued answer">>,
                joined_text(updates(Acc2), <<"agent_message_chunk">>)
            ),
            receive
                {seen_context, Messages} -> assert_loaded_context(Messages)
            after 1000 ->
                erlang:error(missing_capture_context)
            end
        end)
    after
        file:del_dir_r(Temp),
        file:del_dir_r(Store)
    end.

assert_loaded_context(Messages) ->
    ?assertEqual(
        [system, user, assistant, tool_result, assistant, user],
        [maps:get(type, Message) || Message <- Messages]
    ),
    ?assertEqual(<<"first question">>, pi_message:text(lists:nth(2, Messages))),
    ?assertEqual(<<"first answer">>, pi_message:text(lists:nth(5, Messages))),
    ?assertEqual(
        <<"second question">>, pi_message:text(lists:nth(6, Messages))
    ).

session_load_errors_and_empty_test() ->
    Temp = temp_dir(),
    Store = temp_dir(),
    Parent = self(),
    try
        with_conn(dummy_provider(), #{store_dir => Store}, fun(Conn) ->
            init_conn(Conn, #{}),
            Missing = request_error(Conn, 2, <<"session/load">>, #{
                <<"sessionId">> => <<"sess_missing">>,
                <<"cwd">> => Temp,
                <<"mcpServers">> => []
            }),
            ?assertEqual(-32002, maps:get(<<"code">>, Missing)),
            ?assertEqual(
                #{<<"sessionId">> => <<"sess_missing">>},
                maps:get(<<"data">>, Missing)
            ),
            BadParams = request_error(Conn, 3, <<"session/load">>, #{
                <<"cwd">> => Temp, <<"mcpServers">> => []
            }),
            ?assertEqual(-32602, maps:get(<<"code">>, BadParams)),
            BadCwd = request_error(Conn, 4, <<"session/load">>, #{
                <<"sessionId">> => <<"sess_x">>,
                <<"cwd">> => <<"relative">>,
                <<"mcpServers">> => []
            }),
            ?assertEqual(-32602, maps:get(<<"code">>, BadCwd)),
            ok = file:write_file(
                filename:join(Store, <<"sess_corrupt.jsonl">>),
                <<"not json\n">>
            ),
            Corrupt = request_error(Conn, 5, <<"session/load">>, #{
                <<"sessionId">> => <<"sess_corrupt">>,
                <<"cwd">> => Temp,
                <<"mcpServers">> => []
            }),
            ?assertEqual(-32603, maps:get(<<"code">>, Corrupt)),
            Side = new_session(Conn, 6, Temp),
            Active = request_error(Conn, 7, <<"session/load">>, #{
                <<"sessionId">> => Side,
                <<"cwd">> => Temp,
                <<"mcpServers">> => []
            }),
            ?assertEqual(-32603, maps:get(<<"code">>, Active)),
            Parent ! {empty_session, Side}
        end),
        EmptyId =
            receive
                {empty_session, Id} -> Id
            after 1000 ->
                erlang:error(missing_empty_session)
            end,
        with_conn(dummy_provider(), #{store_dir => Store}, fun(Conn2) ->
            init_conn(Conn2, #{}),
            send_request(Conn2, 2, <<"session/load">>, #{
                <<"sessionId">> => EmptyId,
                <<"cwd">> => Temp,
                <<"mcpServers">> => []
            }),
            {ok, Loaded, Acc} = await_prompt(
                Conn2, 2, no_handler(), []
            ),
            ?assertMatch(
                #{
                    <<"modes">> := #{<<"currentModeId">> := <<"ask">>},
                    <<"configOptions">> := [#{<<"id">> := <<"mode">>}]
                },
                Loaded
            ),
            ?assertEqual([], Acc)
        end)
    after
        file:del_dir_r(Temp),
        file:del_dir_r(Store)
    end.

baymax_tools_test() ->
    Prompt = baymax_tools:system_prompt(),
    ?assertNotEqual(nomatch, binary:match(Prompt, <<"Baymax">>)),
    Names = [
        maps:get(name, Tool)
     || Tool <- lists:sublist(baymax_tools:build_local(nil), 5)
    ],
    ?assertEqual(
        [
            <<"read_file">>,
            <<"write_file">>,
            <<"list_files">>,
            <<"search_code">>,
            <<"bash">>
        ],
        Names
    ).

session_management_test() ->
    Temp = temp_dir(),
    Store = temp_dir(),
    try
        with_conn(dummy_provider(), #{store_dir => Store}, fun(Conn) ->
            init_conn(Conn, #{}),
            New = request_result(Conn, 2, <<"session/new">>, #{
                <<"cwd">> => Temp,
                <<"mcpServers">> => [],
                <<"configOptions">> => [
                    #{<<"configId">> => <<"mode">>, <<"value">> => <<"code">>}
                ]
            }),
            SessionId = maps:get(<<"sessionId">>, New),
            ?assertEqual(
                <<"code">>,
                maps:get(
                    <<"currentModeId">>, maps:get(<<"modes">>, New)
                )
            ),
            [Opt] = maps:get(<<"configOptions">>, New),
            ?assertEqual(<<"code">>, maps:get(<<"currentValue">>, Opt)),
            Listed = request_result(Conn, 3, <<"session/list">>, #{
                <<"cwd">> => Temp
            }),
            [Info] = maps:get(<<"sessions">>, Listed),
            ?assertEqual(SessionId, maps:get(<<"sessionId">>, Info)),
            ?assertEqual(Temp, maps:get(<<"cwd">>, Info)),
            ?assert(is_binary(maps:get(<<"updatedAt">>, Info))),
            ?assertEqual(false, maps:is_key(<<"title">>, Info)),
            TitleRes = request_result(Conn, 4, <<"session/set_title">>, #{
                <<"sessionId">> => SessionId,
                <<"title">> => <<"  My  session \n title ">>
            }),
            ?assertEqual(
                <<"My session title">>, maps:get(<<"title">>, TitleRes)
            ),
            Listed2 = request_result(Conn, 5, <<"session/list">>, #{
                <<"cwd">> => Temp
            }),
            [Info2] = maps:get(<<"sessions">>, Listed2),
            ?assertEqual(
                <<"My session title">>, maps:get(<<"title">>, Info2)
            ),
            Opts = request_result(Conn, 6, <<"session/options">>, #{
                <<"cwd">> => Temp, <<"sessionId">> => SessionId
            }),
            [Opt2] = maps:get(<<"configOptions">>, Opts),
            ?assertEqual(<<"code">>, maps:get(<<"currentValue">>, Opt2)),
            Config = request_result(
                Conn, 7, <<"session/set_config_option">>, #{
                    <<"sessionId">> => SessionId,
                    <<"configId">> => <<"mode">>,
                    <<"value">> => <<"readonly">>
                }
            ),
            [Opt3] = maps:get(<<"configOptions">>, Config),
            ?assertEqual(
                <<"readonly">>, maps:get(<<"currentValue">>, Opt3)
            ),
            ?assertEqual(
                #{},
                request_result(Conn, 8, <<"session/set_mode">>, #{
                    <<"sessionId">> => SessionId,
                    <<"modeId">> => <<"ask">>
                })
            ),
            BadMode = request_error(Conn, 9, <<"session/set_mode">>, #{
                <<"sessionId">> => SessionId,
                <<"modeId">> => <<"nope">>
            }),
            ?assertEqual(-32602, maps:get(<<"code">>, BadMode)),
            BadConfig = request_error(
                Conn, 10, <<"session/set_config_option">>, #{
                    <<"sessionId">> => SessionId,
                    <<"configId">> => <<"nope">>,
                    <<"value">> => <<"x">>
                }
            ),
            ?assertEqual(-32602, maps:get(<<"code">>, BadConfig)),
            ?assertEqual(
                #{},
                request_result(Conn, 11, <<"session/close">>, #{
                    <<"sessionId">> => SessionId
                })
            ),
            ?assertEqual(
                #{},
                request_result(Conn, 12, <<"session/close">>, #{
                    <<"sessionId">> => SessionId
                })
            ),
            Unknown = request_error(Conn, 13, <<"session/prompt">>, #{
                <<"sessionId">> => SessionId,
                <<"prompt">> => [
                    #{<<"type">> => <<"text">>, <<"text">> => <<"hi">>}
                ]
            }),
            ?assertEqual(-32002, maps:get(<<"code">>, Unknown)),
            Resumed = request_result(Conn, 14, <<"session/resume">>, #{
                <<"sessionId">> => SessionId,
                <<"cwd">> => Temp,
                <<"mcpServers">> => []
            }),
            ?assertEqual(
                <<"ask">>,
                maps:get(
                    <<"currentModeId">>, maps:get(<<"modes">>, Resumed)
                )
            ),
            ?assertEqual(
                #{},
                request_result(Conn, 15, <<"session/close">>, #{
                    <<"sessionId">> => SessionId
                })
            ),
            ?assertEqual(
                #{},
                request_result(Conn, 16, <<"session/delete">>, #{
                    <<"sessionId">> => SessionId
                })
            ),
            Listed3 = request_result(Conn, 17, <<"session/list">>, #{
                <<"cwd">> => Temp
            }),
            ?assertEqual([], maps:get(<<"sessions">>, Listed3)),
            MissingTitle = request_error(
                Conn, 18, <<"session/set_title">>, #{
                    <<"sessionId">> => SessionId, <<"title">> => <<"x">>
                }
            ),
            ?assertEqual(-32002, maps:get(<<"code">>, MissingTitle)),
            ?assertEqual(
                #{<<"sessionId">> => SessionId},
                maps:get(<<"data">>, MissingTitle)
            ),
            MissingOptions = request_error(Conn, 19, <<"session/options">>, #{
                <<"cwd">> => Temp, <<"sessionId">> => SessionId
            }),
            ?assertEqual(-32002, maps:get(<<"code">>, MissingOptions)),
            BadCursor = request_error(Conn, 20, <<"session/list">>, #{
                <<"cursor">> => <<"@@@">>
            }),
            ?assertEqual(-32602, maps:get(<<"code">>, BadCursor))
        end)
    after
        file:del_dir_r(Temp),
        file:del_dir_r(Store)
    end.

mode_permissions_test() ->
    Temp = temp_dir(),
    try
        Steps = [
            {call_tools, [
                {<<"write_file">>, #{
                    <<"path">> => <<"a.txt">>, <<"content">> => <<"a">>
                }}
            ]},
            {say, <<"wrote">>},
            {call_tools, [
                {<<"write_file">>, #{
                    <<"path">> => <<"b.txt">>, <<"content">> => <<"b">>
                }}
            ]},
            {say, <<"blocked">>}
        ],
        with_scripted(Steps, fun(Conn) ->
            init_conn(Conn, #{}),
            New = request_result(Conn, 2, <<"session/new">>, #{
                <<"cwd">> => Temp,
                <<"mcpServers">> => [],
                <<"configOptions">> => [
                    #{<<"configId">> => <<"mode">>, <<"value">> => <<"code">>}
                ]
            }),
            SessionId = maps:get(<<"sessionId">>, New),
            send_prompt(Conn, 3, SessionId, <<"write a">>),
            {ok, #{<<"stopReason">> := <<"end_turn">>}, Acc1} =
                await_prompt(Conn, 3, no_handler(), []),
            ?assertEqual(
                {ok, <<"a">>},
                file:read_file(filename:join(Temp, <<"a.txt">>))
            ),
            [CallA] = find_tool_call(updates(Acc1), <<"write_file">>),
            CallIdA = maps:get(<<"toolCallId">>, CallA),
            [DoneA] = completed_tool_update(updates(Acc1), CallIdA),
            ?assertEqual(<<"completed">>, maps:get(<<"status">>, DoneA)),
            ?assertEqual(
                #{},
                request_result(Conn, 4, <<"session/set_mode">>, #{
                    <<"sessionId">> => SessionId,
                    <<"modeId">> => <<"readonly">>
                })
            ),
            send_prompt(Conn, 5, SessionId, <<"write b">>),
            {ok, #{<<"stopReason">> := <<"end_turn">>}, Acc2} =
                await_prompt(Conn, 5, no_handler(), []),
            ?assertEqual(
                {error, enoent},
                file:read_file(filename:join(Temp, <<"b.txt">>))
            ),
            [Call] = find_tool_call(updates(Acc2), <<"write_file">>),
            CallId = maps:get(<<"toolCallId">>, Call),
            [Failed] = [
                U
             || #{
                    <<"sessionUpdate">> := <<"tool_call_update">>,
                    <<"toolCallId">> := Id,
                    <<"status">> := <<"failed">>
                } = U <- updates(Acc2),
                Id =:= CallId
            ],
            ?assertEqual(<<"failed">>, maps:get(<<"status">>, Failed)),
            ?assertNotEqual(
                nomatch, binary:match(update_text(Failed), <<"read-only">>)
            )
        end)
    after
        file:del_dir_r(Temp)
    end.

terminal_bridge_test() ->
    Temp = temp_dir(),
    Command = <<"echo hi">>,
    Handler =
        fun(_ReqId, Method, Params, Acc) ->
            case Method of
                <<"session/request_permission">> ->
                    {
                        #{
                            <<"outcome">> => #{
                                <<"outcome">> => <<"selected">>,
                                <<"optionId">> => <<"allow_once">>
                            }
                        },
                        Acc
                    };
                <<"terminal/create">> ->
                    ?assertEqual(<<"sh">>, maps:get(<<"command">>, Params)),
                    ?assertEqual(
                        [<<"-c">>, Command], maps:get(<<"args">>, Params)
                    ),
                    ?assertEqual(Temp, maps:get(<<"cwd">>, Params)),
                    {
                        #{<<"terminalId">> => <<"term_1">>},
                        [{terminal, Method, Params} | Acc]
                    };
                <<"terminal/wait_for_exit">> ->
                    ?assertEqual(
                        <<"term_1">>, maps:get(<<"terminalId">>, Params)
                    ),
                    {
                        #{
                            <<"exitCode">> => 0, <<"signal">> => null
                        },
                        [{terminal, Method, Params} | Acc]
                    };
                <<"terminal/output">> ->
                    {
                        #{
                            <<"output">> => <<"hi\n">>,
                            <<"truncated">> => false
                        },
                        [{terminal, Method, Params} | Acc]
                    };
                <<"terminal/release">> ->
                    {
                        #{},
                        [{terminal, Method, Params} | Acc]
                    };
                Other ->
                    erlang:error({unexpected_client_request, Other})
            end
        end,
    try
        Steps = [
            {call_tools, [
                {<<"bash">>, #{<<"command">> => Command}}
            ]},
            {say, <<"done">>}
        ],
        with_scripted(Steps, fun(Conn) ->
            init_conn(Conn, #{<<"terminal">> => true}),
            SessionId = new_session(Conn, 2, Temp),
            send_prompt(Conn, 3, SessionId, <<"run it">>),
            {ok, #{<<"stopReason">> := <<"end_turn">>}, Acc} =
                await_prompt(Conn, 3, Handler, []),
            Methods = [Method || {terminal, Method, _Params} <- Acc],
            ?assertEqual(
                [
                    <<"terminal/create">>,
                    <<"terminal/wait_for_exit">>,
                    <<"terminal/output">>,
                    <<"terminal/release">>
                ],
                Methods
            ),
            [Call] = find_tool_call(updates(Acc), <<"bash">>),
            CallId = maps:get(<<"toolCallId">>, Call),
            [Done] = completed_tool_update(updates(Acc), CallId),
            ?assertEqual(<<"completed">>, maps:get(<<"status">>, Done)),
            Content = maps:get(<<"content">>, Done),
            ?assert(
                lists:any(
                    fun
                        (
                            #{
                                <<"type">> := <<"terminal">>,
                                <<"terminalId">> := <<"term_1">>
                            }
                        ) ->
                            true;
                        (_) ->
                            false
                    end,
                    Content
                )
            )
        end)
    after
        file:del_dir_r(Temp)
    end.

embedded_resource_prompt_test() ->
    Temp = temp_dir(),
    Parent = self(),
    Capture = fun(_Model, Context, _Options, _Emit) ->
        Messages = maps:get(messages, Context),
        User = lists:last([M || #{type := user} = M <- Messages]),
        Parent ! {captured_user, pi_message:text(User)},
        assistant(model(), [{text, <<"ok">>}], stop)
    end,
    try
        with_conn({model(), Capture}, fun(Conn) ->
            init_conn(Conn, #{}),
            SessionId = new_session(Conn, 2, Temp),
            send_request(Conn, 3, <<"session/prompt">>, #{
                <<"sessionId">> => SessionId,
                <<"prompt">> => [
                    #{
                        <<"type">> => <<"resource">>,
                        <<"resource">> => #{
                            <<"uri">> => <<"file:///tmp/note.txt">>,
                            <<"mimeType">> => <<"text/plain">>,
                            <<"text">> => <<"embedded body">>
                        }
                    }
                ]
            }),
            {ok, #{<<"stopReason">> := <<"end_turn">>}, _Acc} =
                await_prompt(Conn, 3, no_handler(), []),
            receive
                {captured_user, Text} ->
                    ?assertNotEqual(
                        nomatch,
                        binary:match(Text, <<"file:///tmp/note.txt">>)
                    ),
                    ?assertNotEqual(
                        nomatch, binary:match(Text, <<"embedded body">>)
                    )
            after 1000 ->
                erlang:error(missing_captured_user)
            end
        end)
    after
        file:del_dir_r(Temp)
    end.

usage_update_test() ->
    Temp = temp_dir(),
    Usage = (pi_usage:empty())#{total_tokens := 55},
    Message = (assistant(model(), [{text, <<"hi">>}], stop))#{
        usage := Usage
    },
    try
        with_conn({model(), static_fn(Message)}, fun(Conn) ->
            init_conn(Conn, #{}),
            SessionId = new_session(Conn, 2, Temp),
            send_prompt(Conn, 3, SessionId, <<"hi">>),
            {ok, _, Acc} = await_prompt(Conn, 3, no_handler(), []),
            UsageUpdates = updates_of_type(
                updates(Acc), <<"usage_update">>
            ),
            ?assertEqual(
                [
                    #{
                        <<"sessionUpdate">> => <<"usage_update">>,
                        <<"used">> => 55,
                        <<"size">> => 128000
                    }
                ],
                UsageUpdates
            )
        end)
    after
        file:del_dir_r(Temp)
    end.

auth_status_request_test() ->
    with_conn(dummy_provider(), fun(Conn) ->
        init_conn(Conn, #{}),
        Status = request_result(Conn, 2, <<"auth/status">>, #{}),
        State = maps:get(<<"state">>, Status),
        ?assert(
            State =:= <<"authenticated">> orelse
                State =:= <<"unauthenticated">>
        ),
        case maps:get(<<"accounts">>, Status, []) of
            [] ->
                ?assertEqual(<<"unauthenticated">>, State);
            [Account | _] ->
                ?assertEqual(<<"authenticated">>, State),
                ?assert(is_binary(maps:get(<<"label">>, Account))),
                ?assertEqual(true, maps:get(<<"active">>, Account)),
                ?assertEqual(false, maps:is_key(<<"key">>, Account))
        end
    end).

image_and_audio_prompt_test() ->
    Temp = temp_dir(),
    Parent = self(),
    Capture = fun(_Model, Context, _Options, _Emit) ->
        Messages = maps:get(messages, Context),
        User = lists:last([M || #{type := user} = M <- Messages]),
        Parent ! {captured_parts, maps:get(content, User)},
        assistant(model(), [{text, <<"saw media">>}], stop)
    end,
    try
        with_conn({model(), Capture}, fun(Conn) ->
            init_conn(Conn, #{}),
            SessionId = new_session(Conn, 2, Temp),
            send_request(Conn, 3, <<"session/prompt">>, #{
                <<"sessionId">> => SessionId,
                <<"prompt">> => [
                    #{<<"type">> => <<"text">>, <<"text">> => <<"look">>},
                    #{
                        <<"type">> => <<"image">>,
                        <<"mimeType">> => <<"image/png">>,
                        <<"data">> => base64:encode(<<"png-data">>)
                    },
                    #{
                        <<"type">> => <<"audio">>,
                        <<"mimeType">> => <<"audio/wav">>,
                        <<"data">> => base64:encode(<<"wav-data">>)
                    }
                ]
            }),
            {ok, #{<<"stopReason">> := <<"end_turn">>}, _Acc} =
                await_prompt(Conn, 3, no_handler(), []),
            receive
                {captured_parts, Parts} ->
                    ?assert(
                        lists:member({text, <<"look">>}, Parts)
                    ),
                    ?assert(
                        lists:member(
                            {image, <<"png-data">>, <<"image/png">>},
                            Parts
                        )
                    ),
                    ?assert(
                        lists:member(
                            {audio, <<"wav-data">>, <<"audio/wav">>},
                            Parts
                        )
                    )
            after 1000 ->
                erlang:error(missing_captured_parts)
            end
        end)
    after
        file:del_dir_r(Temp)
    end.

slash_commands_and_ready_test() ->
    Temp = temp_dir(),
    try
        with_conn(dummy_provider(), fun(Conn) ->
            init_conn(Conn, #{}),
            send_request(Conn, 2, <<"session/new">>, #{
                <<"cwd">> => Temp,
                <<"mcpServers">> => []
            }),
            {ok, New, _} = await_prompt(Conn, 2, no_handler(), []),
            SessionId = maps:get(<<"sessionId">>, New),
            Ready = next_message(),
            ?assertEqual(<<"session/update">>, maps:get(<<"method">>, Ready)),
            ReadyParams = maps:get(<<"params">>, Ready),
            ?assertEqual(SessionId, maps:get(<<"sessionId">>, ReadyParams)),
            ReadyUpdate = maps:get(<<"update">>, ReadyParams),
            ?assertEqual(
                <<"available_commands_update">>,
                maps:get(<<"sessionUpdate">>, ReadyUpdate)
            ),
            Names = [
                maps:get(<<"name">>, C)
             || C <- maps:get(<<"availableCommands">>, ReadyUpdate)
            ],
            ?assertEqual([<<"help">>, <<"status">>], Names),
            send_prompt(Conn, 3, SessionId, <<"/help">>),
            {ok, #{<<"stopReason">> := <<"end_turn">>}, Acc1} =
                await_prompt(Conn, 3, no_handler(), []),
            HelpText = joined_text(
                updates(Acc1), <<"agent_message_chunk">>
            ),
            ?assertNotEqual(nomatch, binary:match(HelpText, <<"/help">>)),
            send_prompt(Conn, 4, SessionId, <<"/status">>),
            {ok, #{<<"stopReason">> := <<"end_turn">>}, Acc2} =
                await_prompt(Conn, 4, no_handler(), []),
            StatusText = joined_text(
                updates(Acc2), <<"agent_message_chunk">>
            ),
            ?assertNotEqual(nomatch, binary:match(StatusText, <<"ask">>)),
            ?assertNotEqual(
                nomatch, binary:match(StatusText, <<"test-model">>)
            )
        end)
    after
        file:del_dir_r(Temp)
    end.

compaction_command_test() ->
    Temp = temp_dir(),
    Store = temp_dir(),
    Steps = [
        {say, <<"hello">>},
        {say, <<"summary text">>},
        {say, <<"after compact">>}
    ],
    Caps = #{<<"session">> => #{<<"compaction">> => #{}}},
    try
        with_scripted(Steps, #{store_dir => Store}, fun(Conn) ->
            init_conn(Conn, Caps),
            send_request(Conn, 2, <<"session/new">>, #{
                <<"cwd">> => Temp,
                <<"mcpServers">> => []
            }),
            {ok, New, _} = await_prompt(Conn, 2, no_handler(), []),
            SessionId = maps:get(<<"sessionId">>, New),
            Ready = next_message(),
            ReadyUpdate = maps:get(
                <<"update">>, maps:get(<<"params">>, Ready)
            ),
            Names = [
                maps:get(<<"name">>, C)
             || C <- maps:get(<<"availableCommands">>, ReadyUpdate)
            ],
            ?assert(lists:member(<<"compact">>, Names)),
            send_prompt(Conn, 3, SessionId, <<"hi">>),
            {ok, #{<<"stopReason">> := <<"end_turn">>}, Acc1} =
                await_prompt(Conn, 3, no_handler(), []),
            ?assertEqual(
                <<"hello">>,
                joined_text(updates(Acc1), <<"agent_message_chunk">>)
            ),
            send_prompt(Conn, 4, SessionId, <<"/compact">>),
            {ok, #{<<"stopReason">> := <<"end_turn">>}, Acc2} =
                await_prompt(Conn, 4, no_handler(), []),
            Compactions = updates_of_type(
                updates(Acc2), <<"compaction_update">>
            ),
            ?assertEqual(
                [<<"in_progress">>, <<"completed">>],
                [maps:get(<<"status">>, U) || U <- Compactions]
            ),
            [Completed] = [
                U
             || U <- Compactions,
                maps:get(<<"status">>, U) =:= <<"completed">>
            ],
            [Summary] = maps:get(<<"summary">>, Completed),
            ?assertEqual(<<"summary text">>, maps:get(<<"text">>, Summary)),
            {ok, Stored} = baymax_session_store:load(Store, SessionId),
            [SummaryMessage | _] = maps:get(messages, Stored),
            ?assertEqual(user, maps:get(type, SummaryMessage)),
            ?assertNotEqual(
                nomatch,
                binary:match(
                    pi_message:text(SummaryMessage), <<"summary text">>
                )
            ),
            send_prompt(Conn, 5, SessionId, <<"next">>),
            {ok, #{<<"stopReason">> := <<"end_turn">>}, Acc3} =
                await_prompt(Conn, 5, no_handler(), []),
            ?assertEqual(
                <<"after compact">>,
                joined_text(updates(Acc3), <<"agent_message_chunk">>)
            )
        end)
    after
        file:del_dir_r(Temp),
        file:del_dir_r(Store)
    end.

plan_tool_test() ->
    Temp = temp_dir(),
    Entry = #{
        <<"content">> => <<"Step one">>,
        <<"priority">> => <<"high">>,
        <<"status">> => <<"pending">>
    },
    Steps = [
        {call_tools, [
            {<<"update_plan">>, #{
                <<"plan_id">> => <<"p1">>,
                <<"entries">> => [Entry]
            }}
        ]},
        {say, <<"planned">>}
    ],
    Caps = #{<<"plan">> => #{}},
    try
        with_scripted(Steps, fun(Conn) ->
            init_conn(Conn, Caps),
            SessionId = new_session(Conn, 2, Temp),
            send_prompt(Conn, 3, SessionId, <<"plan it">>),
            {ok, #{<<"stopReason">> := <<"end_turn">>}, Acc} =
                await_prompt(Conn, 3, no_handler(), []),
            [PlanUpdate] = updates_of_type(
                updates(Acc), <<"plan_update">>
            ),
            Plan = maps:get(<<"plan">>, PlanUpdate),
            ?assertEqual(<<"p1">>, maps:get(<<"planId">>, Plan)),
            ?assertEqual(<<"items">>, maps:get(<<"type">>, Plan)),
            ?assertEqual([Entry], maps:get(<<"entries">>, Plan))
        end)
    after
        file:del_dir_r(Temp)
    end.

elicitation_tool_test() ->
    Temp = temp_dir(),
    Steps = [
        {call_tools, [
            {<<"ask_user">>, #{
                <<"question">> => <<"Pick one">>,
                <<"choices">> => [<<"a">>, <<"b">>]
            }}
        ]},
        {say, <<"done">>}
    ],
    Caps = #{<<"elicitation">> => #{<<"form">> => #{}}},
    Handler =
        fun(_ReqId, Method, Params, Acc) ->
            case Method of
                <<"elicitation/create">> ->
                    ?assertEqual(<<"form">>, maps:get(<<"mode">>, Params)),
                    ?assertEqual(
                        <<"Pick one">>, maps:get(<<"message">>, Params)
                    ),
                    Schema = maps:get(<<"requestedSchema">>, Params),
                    Property = maps:get(
                        <<"answer">>,
                        maps:get(<<"properties">>, Schema)
                    ),
                    ?assertEqual(
                        [<<"a">>, <<"b">>], maps:get(<<"enum">>, Property)
                    ),
                    {
                        #{
                            <<"action">> => <<"accept">>,
                            <<"content">> => #{<<"answer">> => <<"b">>}
                        },
                        [{elicitation, Params} | Acc]
                    };
                Other ->
                    erlang:error({unexpected_client_request, Other})
            end
        end,
    try
        with_scripted(Steps, fun(Conn) ->
            init_conn(Conn, Caps),
            SessionId = new_session(Conn, 2, Temp),
            send_prompt(Conn, 3, SessionId, <<"ask">>),
            {ok, #{<<"stopReason">> := <<"end_turn">>}, Acc} =
                await_prompt(Conn, 3, Handler, []),
            ?assertMatch(
                [[{elicitation, _}]],
                [_] = [
                    [E || {elicitation, _} = E <- Acc]
                ]
            ),
            [Call] = find_tool_call(updates(Acc), <<"ask_user">>),
            CallId = maps:get(<<"toolCallId">>, Call),
            [Done] = completed_tool_update(updates(Acc), CallId),
            ?assertEqual(<<"b">>, update_text(Done))
        end)
    after
        file:del_dir_r(Temp)
    end.

subagent_delegation_test() ->
    Temp = temp_dir(),
    Steps = [
        {call_tools, [
            {<<"delegate_task">>, #{
                <<"task">> => <<"research x">>,
                <<"title">> => <<"Researcher">>
            }}
        ]},
        {say, <<"child findings">>},
        {say, <<"final answer">>}
    ],
    Caps = #{<<"subagents">> => #{}},
    try
        with_scripted(Steps, fun(Conn) ->
            init_conn(Conn, Caps),
            SessionId = new_session(Conn, 2, Temp),
            send_prompt(Conn, 3, SessionId, <<"delegate">>),
            {ok, #{<<"stopReason">> := <<"end_turn">>}, Acc} =
                await_prompt(Conn, 3, no_handler(), []),
            Updates = updates(Acc),
            Announcements = updates_of_type(
                Updates, <<"subagent_update">>
            ),
            Running = hd(Announcements),
            ChildId = maps:get(<<"sessionId">>, Running),
            ?assertEqual(<<"Researcher">>, maps:get(<<"title">>, Running)),
            ?assertEqual(
                <<"running">>,
                maps:get(<<"state">>, maps:get(<<"state">>, Running))
            ),
            Idle = lists:last(Announcements),
            ?assertEqual(
                <<"idle">>, maps:get(<<"state">>, maps:get(<<"state">>, Idle))
            ),
            ?assertEqual(
                <<"end_turn">>,
                maps:get(<<"stopReason">>, maps:get(<<"state">>, Idle))
            ),
            ChildUpdates = [
                U
             || {update, Sid, U} <- Acc,
                Sid =:= ChildId
            ],
            [MessageUpdate] = [
                U
             || #{<<"sessionUpdate">> := <<"session_message">>} = U <-
                    ChildUpdates
            ],
            [MessageContent] = maps:get(<<"content">>, MessageUpdate),
            ?assertEqual(
                <<"research x">>, maps:get(<<"text">>, MessageContent)
            ),
            ?assertEqual(
                SessionId, maps:get(<<"senderSessionId">>, MessageUpdate)
            ),
            ?assertEqual(
                ChildId, maps:get(<<"recipientSessionId">>, MessageUpdate)
            ),
            ?assertEqual(
                <<"child findings">>,
                joined_text(ChildUpdates, <<"agent_message_chunk">>)
            ),
            [Call] = find_tool_call(Updates, <<"delegate_task">>),
            CallId = maps:get(<<"toolCallId">>, Call),
            [Done] = completed_tool_update(Updates, CallId),
            Content = maps:get(<<"content">>, Done),
            ?assert(
                lists:any(
                    fun
                        (
                            #{
                                <<"type">> := <<"session">>,
                                <<"sessionId">> := Cid
                            }
                        ) ->
                            Cid =:= ChildId;
                        (_) ->
                            false
                    end,
                    Content
                )
            ),
            ParentChunks = [
                U
             || {update, Sid, U} <- Acc,
                Sid =:= SessionId
            ],
            ?assertEqual(
                <<"final answer">>,
                joined_text(ParentChunks, <<"agent_message_chunk">>)
            )
        end)
    after
        file:del_dir_r(Temp)
    end.

mcp_session_tool_test() ->
    Temp = temp_dir(),
    Script = baymax_mcp_tests:write_echo_server(Temp),
    Escript =
        case os:find_executable("escript") of
            false -> erlang:error(escript_not_found);
            EscriptPath -> list_to_binary(EscriptPath)
        end,
    Server = #{
        <<"name">> => <<"echo">>,
        <<"command">> => Escript,
        <<"args">> => [Script],
        <<"env">> => []
    },
    Steps = [
        {call_tools, [
            {<<"mcp__echo__echo">>, #{<<"text">> => <<"via mcp">>}}
        ]},
        {say, <<"done">>}
    ],
    try
        with_scripted(Steps, fun(Conn) ->
            init_conn(Conn, #{}),
            New = request_result(Conn, 2, <<"session/new">>, #{
                <<"cwd">> => Temp,
                <<"mcpServers">> => [Server]
            }),
            SessionId = maps:get(<<"sessionId">>, New),
            send_prompt(Conn, 3, SessionId, <<"use mcp">>),
            {ok, #{<<"stopReason">> := <<"end_turn">>}, Acc} =
                await_prompt(Conn, 3, no_handler(), []),
            [Call] = find_tool_call(updates(Acc), <<"mcp__echo__echo">>),
            CallId = maps:get(<<"toolCallId">>, Call),
            [Done] = completed_tool_update(updates(Acc), CallId),
            ?assertEqual(<<"echo: via mcp">>, update_text(Done))
        end)
    after
        file:del_dir_r(Temp)
    end.

mcp_failure_notice_test() ->
    Temp = temp_dir(),
    Caps = #{<<"session">> => #{<<"notices">> => #{}}},
    Bad = #{
        <<"name">> => <<"broken">>,
        <<"command">> => <<"/nonexistent/mcp-server">>,
        <<"args">> => [],
        <<"env">> => []
    },
    try
        with_conn(dummy_provider(), fun(Conn) ->
            init_conn(Conn, Caps),
            send_request(Conn, 2, <<"session/new">>, #{
                <<"cwd">> => Temp,
                <<"mcpServers">> => [Bad]
            }),
            {ok, _New, _} = await_prompt(Conn, 2, no_handler(), []),
            Commands = next_message(),
            ?assertEqual(
                <<"available_commands_update">>,
                maps:get(
                    <<"sessionUpdate">>,
                    maps:get(<<"update">>, maps:get(<<"params">>, Commands))
                )
            ),
            Notice = next_message(),
            NoticeUpdate = maps:get(
                <<"update">>, maps:get(<<"params">>, Notice)
            ),
            ?assertEqual(
                <<"notice">>, maps:get(<<"sessionUpdate">>, NoticeUpdate)
            ),
            ?assertEqual(
                <<"warning">>, maps:get(<<"severity">>, NoticeUpdate)
            ),
            ?assertEqual(
                <<"MCP server unavailable">>,
                maps:get(<<"title">>, NoticeUpdate)
            )
        end)
    after
        file:del_dir_r(Temp)
    end.

boolean_config_option_test() ->
    Temp = temp_dir(),
    Caps = #{
        <<"session">> => #{
            <<"configOptions">> => #{<<"boolean">> => #{}}
        }
    },
    try
        with_conn(dummy_provider(), fun(Conn) ->
            init_conn(Conn, Caps),
            New = request_result(Conn, 2, <<"session/new">>, #{
                <<"cwd">> => Temp,
                <<"mcpServers">> => []
            }),
            SessionId = maps:get(<<"sessionId">>, New),
            [ModeOpt, BoolOpt] = maps:get(<<"configOptions">>, New),
            ?assertEqual(<<"mode">>, maps:get(<<"id">>, ModeOpt)),
            ?assertEqual(<<"auto_approve">>, maps:get(<<"id">>, BoolOpt)),
            ?assertEqual(<<"boolean">>, maps:get(<<"type">>, BoolOpt)),
            ?assertEqual(false, maps:get(<<"currentValue">>, BoolOpt)),
            Enabled = request_result(
                Conn, 3, <<"session/set_config_option">>, #{
                    <<"sessionId">> => SessionId,
                    <<"configId">> => <<"auto_approve">>,
                    <<"type">> => <<"boolean">>,
                    <<"value">> => true
                }
            ),
            [Mode2, Bool2] = maps:get(<<"configOptions">>, Enabled),
            ?assertEqual(<<"code">>, maps:get(<<"currentValue">>, Mode2)),
            ?assertEqual(true, maps:get(<<"currentValue">>, Bool2)),
            Disabled = request_result(
                Conn, 4, <<"session/set_config_option">>, #{
                    <<"sessionId">> => SessionId,
                    <<"configId">> => <<"auto_approve">>,
                    <<"type">> => <<"boolean">>,
                    <<"value">> => false
                }
            ),
            [Mode3, Bool3] = maps:get(<<"configOptions">>, Disabled),
            ?assertEqual(<<"ask">>, maps:get(<<"currentValue">>, Mode3)),
            ?assertEqual(false, maps:get(<<"currentValue">>, Bool3)),
            Initial = request_result(Conn, 5, <<"session/new">>, #{
                <<"cwd">> => Temp,
                <<"mcpServers">> => [],
                <<"configOptions">> => [
                    #{
                        <<"configId">> => <<"auto_approve">>,
                        <<"type">> => <<"boolean">>,
                        <<"value">> => true
                    }
                ]
            }),
            ?assertEqual(
                <<"code">>,
                maps:get(
                    <<"currentModeId">>, maps:get(<<"modes">>, Initial)
                )
            )
        end)
    after
        file:del_dir_r(Temp)
    end.

message_id_updates_test() ->
    Temp = temp_dir(),
    try
        with_scripted([{say, <<"hello">>}], fun(Conn) ->
            init_conn(Conn, #{}),
            SessionId = new_session(Conn, 2, Temp),
            send_prompt(Conn, 3, SessionId, <<"hi">>),
            {ok, #{<<"stopReason">> := <<"end_turn">>}, Acc} =
                await_prompt(Conn, 3, no_handler(), []),
            Chunks = updates_of_type(
                updates(Acc), <<"agent_message_chunk">>
            ),
            ?assertMatch([_ | _], Chunks),
            Ids = [maps:get(<<"messageId">>, C, undefined) || C <- Chunks],
            ?assert(lists:all(fun is_binary/1, Ids)),
            ?assertEqual(1, length(lists:usort(Ids)))
        end)
    after
        file:del_dir_r(Temp)
    end.

list_files_tool_test() ->
    Temp = temp_dir(),
    Steps = [
        {call_tools, [
            {<<"list_files">>, #{<<"glob">> => <<"*.txt">>}}
        ]},
        {say, <<"listed">>}
    ],
    try
        ok = file:write_file(filename:join(Temp, <<"note.txt">>), <<"x">>),
        with_scripted(Steps, fun(Conn) ->
            init_conn(Conn, #{}),
            SessionId = new_session(Conn, 2, Temp),
            send_prompt(Conn, 3, SessionId, <<"list">>),
            {ok, #{<<"stopReason">> := <<"end_turn">>}, Acc} =
                await_prompt(Conn, 3, no_handler(), []),
            [Call] = find_tool_call(updates(Acc), <<"list_files">>),
            ?assertEqual(<<"List files">>, maps:get(<<"title">>, Call)),
            ?assertEqual(<<"read">>, maps:get(<<"kind">>, Call)),
            CallId = maps:get(<<"toolCallId">>, Call),
            [Done] = completed_tool_update(updates(Acc), CallId),
            ?assertEqual(
                <<"note.txt">>, update_text(Done)
            )
        end)
    after
        file:del_dir_r(Temp)
    end.

search_code_tool_test() ->
    case rg_available() of
        false ->
            ok;
        true ->
            search_code_tool_run()
    end.

rg_available() ->
    case os:find_executable("rg") of
        false ->
            filelib:is_regular("/usr/bin/rg") orelse
                filelib:is_regular("/opt/homebrew/bin/rg") orelse
                filelib:is_regular("/usr/local/bin/rg");
        _Path ->
            true
    end.

search_code_tool_run() ->
    Temp = temp_dir(),
    Steps = [
        {call_tools, [
            {<<"search_code">>, #{<<"query">> => <<"hello">>}}
        ]},
        {say, <<"searched">>}
    ],
    try
        ok = file:write_file(
            filename:join(Temp, <<"note.txt">>), <<"hello\n">>
        ),
        with_scripted(Steps, fun(Conn) ->
            init_conn(Conn, #{}),
            SessionId = new_session(Conn, 2, Temp),
            send_prompt(Conn, 3, SessionId, <<"search">>),
            {ok, #{<<"stopReason">> := <<"end_turn">>}, Acc} =
                await_prompt(Conn, 3, no_handler(), []),
            [Call] = find_tool_call(updates(Acc), <<"search_code">>),
            ?assertEqual(
                <<"Search code: hello">>, maps:get(<<"title">>, Call)
            ),
            ?assertEqual(<<"search">>, maps:get(<<"kind">>, Call)),
            CallId = maps:get(<<"toolCallId">>, Call),
            [Done] = completed_tool_update(updates(Acc), CallId),
            ?assertNotEqual(
                nomatch,
                binary:match(update_text(Done), <<"note.txt:1:1: hello">>)
            )
        end)
    after
        file:del_dir_r(Temp)
    end.
