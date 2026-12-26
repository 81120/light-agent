-module(acp_conn).

-behaviour(gen_server).

-export([
    start_link/1,
    handle_line/2,
    call_client/5,
    session_update/3,
    session_update_sync/3,
    prompt_done/4,
    register_child/3,
    auth_status_update/2,
    elicitation_complete/2
]).

-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2]).

-spec start_link(map()) -> {ok, pid()} | {error, term()} | ignore.
-spec handle_line(pid(), binary()) -> ok.
-spec call_client(pid(), binary(), binary(), map(), timeout()) ->
    {ok, term()} | {error, term()}.
-spec session_update(pid(), binary(), map()) -> ok.
-spec session_update_sync(pid(), binary(), map()) -> ok | {error, term()}.
-spec prompt_done(pid(), binary(), term(), term()) -> ok.
-spec register_child(pid(), binary(), binary()) -> ok | {error, term()}.
-spec auth_status_update(pid(), map()) -> ok.
-spec elicitation_complete(pid(), binary()) -> ok.
-spec init(map()) -> {ok, map()}.
-spec handle_call(term(), {pid(), term()}, map()) ->
    {reply, term(), map()} | {noreply, map()}.
-spec handle_cast(term(), map()) -> {noreply, map()}.
-spec handle_info(term(), map()) -> {noreply, map()}.
-spec terminate(term(), map()) -> ok.

start_link(Opts) ->
    gen_server:start_link(?MODULE, Opts, []).

handle_line(Conn, Line) ->
    gen_server:call(Conn, {line, Line}, infinity).

call_client(Conn, SessionId, Method, Params, Timeout) ->
    try
        gen_server:call(
            Conn,
            {call_client, SessionId, Method, Params, Timeout},
            infinity
        )
    catch
        exit:_ -> {error, connection_closed}
    end.

session_update(Conn, SessionId, Update) ->
    gen_server:cast(Conn, {session_update, SessionId, Update}).

session_update_sync(Conn, SessionId, Update) ->
    try
        gen_server:call(Conn, {session_update, SessionId, Update}, 5000)
    catch
        exit:_ -> {error, connection_closed}
    end.

prompt_done(Conn, SessionId, RequestId, Outcome) ->
    gen_server:cast(Conn, {prompt_done, SessionId, RequestId, Outcome}).

register_child(Conn, ParentId, ChildId) ->
    try
        gen_server:call(Conn, {register_child, ParentId, ChildId}, 5000)
    catch
        exit:_ -> {error, connection_closed}
    end.

auth_status_update(Conn, Status) ->
    gen_server:cast(Conn, {auth_status_update, Status}).

elicitation_complete(Conn, ElicitationId) ->
    gen_server:cast(Conn, {elicitation_complete, ElicitationId}).

init(Opts) ->
    process_flag(trap_exit, true),
    Writer = maps:get(writer, Opts, fun default_writer/1),
    {ok, #{
        writer => Writer,
        handler => maps:get(handler, Opts),
        handler_opts => maps:get(handler_opts, Opts, #{}),
        initialized => false,
        client_caps => acp_protocol:normalize_client_caps(#{}),
        sessions => #{},
        child_sessions => #{},
        next_client_id => 1 bsl 20,
        pending => #{},
        prompts => #{},
        session_prompts => #{},
        cancelled_sessions => #{}
    }}.

handle_call({line, Line}, _From, State) ->
    State1 = process_line(Line, State),
    {reply, ok, State1};
handle_call({session_update, SessionId, Update}, _From, State) ->
    State1 = emit_session_update(SessionId, Update, State),
    {reply, ok, State1};
handle_call(
    {call_client, SessionId, Method, Params, Timeout}, From, State
) when is_binary(SessionId), is_binary(Method), is_map(Params) ->
    case maps:is_key(SessionId, maps:get(cancelled_sessions, State)) of
        true ->
            {reply, {error, cancelled}, State};
        false ->
            RequestId = maps:get(next_client_id, State),
            Request = acp_protocol:rpc_request(
                RequestId, Method, Params
            ),
            State1 = emit(State, Request),
            Timer = schedule_timeout(Timeout, RequestId),
            Entry = #{
                from => From,
                session_id => SessionId,
                timer => Timer
            },
            Pending = (maps:get(pending, State1))#{RequestId => Entry},
            State2 = State1#{
                next_client_id := RequestId + 1,
                pending := Pending
            },
            {noreply, State2}
    end;
handle_call({register_child, ParentId, ChildId}, _From, State) ->
    Sessions = maps:get(sessions, State),
    Children = maps:get(child_sessions, State),
    case
        maps:is_key(ParentId, Sessions) andalso
            ChildId =/= ParentId andalso
            not maps:is_key(ChildId, Sessions)
    of
        true ->
            {reply, ok, State#{
                child_sessions := Children#{ChildId => #{parent => ParentId}}
            }};
        false ->
            {reply, {error, invalid_parent}, State}
    end;
handle_call(_Request, _From, State) ->
    {reply, {error, unknown_call}, State}.

handle_cast({session_update, SessionId, Update}, State) ->
    {noreply, emit_session_update(SessionId, Update, State)};
handle_cast({prompt_done, SessionId, RequestId, Outcome}, State) ->
    {noreply, finish_prompt(SessionId, RequestId, Outcome, State)};
handle_cast({auth_status_update, Status}, State) when is_map(Status) ->
    Notification = acp_protocol:rpc_notification(
        <<"auth/status_update">>,
        acp_updates:auth_status_update(Status)
    ),
    {noreply, emit(State, Notification)};
handle_cast({elicitation_complete, ElicitationId}, State) ->
    Notification = acp_protocol:rpc_notification(
        <<"elicitation/complete">>,
        #{<<"elicitationId">> => ElicitationId}
    ),
    {noreply, emit(State, Notification)};
handle_cast(_Message, State) ->
    {noreply, State}.

handle_info({client_timeout, RequestId}, State) ->
    Pending = maps:get(pending, State),
    case maps:find(RequestId, Pending) of
        error ->
            {noreply, State};
        {ok, Entry} ->
            Notification = acp_protocol:rpc_notification(
                <<"$/cancel_request">>,
                #{<<"requestId">> => RequestId}
            ),
            State1 = emit(State, Notification),
            reply_entry(Entry, {error, timeout}),
            {noreply, State1#{
                pending := maps:remove(RequestId, Pending)
            }}
    end;
handle_info({'EXIT', Pid, Reason}, State) ->
    {noreply, handle_exit(Pid, Reason, State)};
handle_info(_Message, State) ->
    {noreply, State}.

terminate(_Reason, State) ->
    Pending = maps:get(pending, State),
    maps:foreach(
        fun(_RequestId, Entry) ->
            cancel_timer(maps:get(timer, Entry)),
            reply_entry(Entry, {error, connection_closed})
        end,
        Pending
    ),
    maps:foreach(
        fun(_SessionId, Pid) ->
            _ =
                try
                    gen_server:stop(Pid, shutdown, 2000)
                catch
                    _:_ -> ok
                end
        end,
        maps:get(sessions, State)
    ),
    ok.

process_line(Line, State) ->
    case acp_protocol:parse_line(Line) of
        error ->
            emit_error(State, null, -32700, <<"Parse error">>, nil);
        {ok, Message} ->
            handle_message(Message, State)
    end.

handle_message(#{<<"method">> := Method} = Message, State) when
    is_binary(Method)
->
    case maps:get(<<"jsonrpc">>, Message, nil) of
        <<"2.0">> ->
            case maps:is_key(<<"id">>, Message) of
                true -> handle_request(Message, Method, State);
                false -> handle_notification(Message, Method, State)
            end;
        _ ->
            invalid_request(Message, State)
    end;
handle_message(#{<<"method">> := _Method} = Message, State) ->
    invalid_request(Message, State);
handle_message(#{<<"jsonrpc">> := <<"2.0">>, <<"id">> := _Id} = Message, State) ->
    handle_response(Message, State);
handle_message(Message, State) when is_map(Message) ->
    invalid_request(Message, State);
handle_message(_Value, State) ->
    emit_error(State, null, -32600, <<"Invalid request">>, nil).

handle_request(Message, Method, State) ->
    Id = maps:get(<<"id">>, Message),
    Params = maps:get(<<"params">>, Message, #{}),
    case valid_id(Id) of
        false ->
            emit_error(State, null, -32600, <<"Invalid request">>, nil);
        true ->
            case maps:get(initialized, State) of
                false when Method =/= <<"initialize">> ->
                    emit_error(
                        State, Id, -32600, <<"Invalid request">>, nil
                    );
                _ ->
                    route_request(Method, Id, Params, State)
            end
    end.

route_request(<<"initialize">>, Id, Params, State) ->
    case acp_protocol:validate_initialize(Params) of
        {error, Message} ->
            emit_error(State, Id, -32602, Message, nil);
        {ok, #{client_caps := Caps, protocol_version := Version}} ->
            State1 = State#{initialized := true, client_caps := Caps},
            Handler = maps:get(handler, State1),
            Info = acp_handler:initialize_result(Handler),
            Result = Info#{
                <<"protocolVersion">> =>
                    acp_protocol:protocol_version(Version)
            },
            emit(State1, acp_protocol:rpc_result(Id, Result))
    end;
route_request(<<"session/new">>, Id, Params, State) ->
    case acp_protocol:validate_new_session(Params) of
        {error, Message} ->
            emit_error(State, Id, -32602, Message, nil);
        {ok, Session} ->
            case create_session(Session, State) of
                {ok, SessionId, Extra, State1} ->
                    Result = Extra#{<<"sessionId">> => SessionId},
                    emit(State1, acp_protocol:rpc_result(Id, Result));
                {error, Reason} ->
                    handler_error(State, Id, Reason, nil)
            end
    end;
route_request(<<"session/load">>, Id, Params, State) ->
    route_load_session(Id, Params, State);
route_request(<<"session/resume">>, Id, Params, State) ->
    route_resume_session(Id, Params, State);
route_request(<<"session/close">>, Id, Params, State) ->
    route_close_session(Id, Params, State);
route_request(<<"session/list">>, Id, Params, State) ->
    route_list_sessions(Id, Params, State);
route_request(<<"session/delete">>, Id, Params, State) ->
    route_delete_session(Id, Params, State);
route_request(<<"session/set_title">>, Id, Params, State) ->
    route_set_title(Id, Params, State);
route_request(<<"session/set_mode">>, Id, Params, State) ->
    route_set_mode(Id, Params, State);
route_request(<<"session/set_config_option">>, Id, Params, State) ->
    route_set_config_option(Id, Params, State);
route_request(<<"session/options">>, Id, Params, State) ->
    route_session_options(Id, Params, State);
route_request(<<"session/prompt">>, Id, Params, State) ->
    route_prompt(Id, Params, State);
route_request(<<"authenticate">>, Id, Params, State) ->
    route_authenticate(Id, Params, State);
route_request(<<"logout">>, Id, Params, State) ->
    route_logout(Id, Params, State);
route_request(<<"auth/status">>, Id, Params, State) ->
    route_auth_status(Id, Params, State);
route_request(Method, Id, Params, State) when is_binary(Method) ->
    case is_extension_method(Method) of
        true ->
            route_extension(Method, Id, Params, State);
        false ->
            emit_error(State, Id, -32601, <<"Method not found">>, nil)
    end.

route_authenticate(Id, Params, State) ->
    case acp_protocol:validate_authenticate(Params) of
        {error, Message} ->
            emit_error(State, Id, -32602, Message, nil);
        {ok, #{method_id := MethodId}} ->
            Handler = maps:get(handler, State),
            Context = base_context(State),
            case acp_handler:authenticate(Handler, MethodId, Context) of
                ok ->
                    emit(State, acp_protocol:rpc_result(Id, #{}));
                {error, Reason} ->
                    handler_error(State, Id, Reason, nil)
            end
    end.

route_logout(Id, Params, State) ->
    case acp_protocol:validate_no_params(Params) of
        {error, Message} ->
            emit_error(State, Id, -32602, Message, nil);
        {ok, #{}} ->
            Handler = maps:get(handler, State),
            Context = base_context(State),
            case acp_handler:logout(Handler, Context) of
                ok ->
                    emit(State, acp_protocol:rpc_result(Id, #{}));
                {error, Reason} ->
                    handler_error(State, Id, Reason, nil)
            end
    end.

route_auth_status(Id, Params, State) ->
    case acp_protocol:validate_no_params(Params) of
        {error, Message} ->
            emit_error(State, Id, -32602, Message, nil);
        {ok, #{}} ->
            Handler = maps:get(handler, State),
            Context = base_context(State),
            case acp_handler:auth_status(Handler, Context) of
                {ok, Status} ->
                    emit(State, acp_protocol:rpc_result(Id, Status));
                {error, Reason} ->
                    handler_error(State, Id, Reason, nil)
            end
    end.

route_extension(Method, Id, Params, State) ->
    Handler = maps:get(handler, State),
    Context = base_context(State),
    case acp_handler:handle_extension(Handler, Method, Id, Params, Context) of
        not_handled ->
            emit_error(State, Id, -32601, <<"Method not found">>, nil);
        {ok, Result} ->
            emit(State, acp_protocol:rpc_result(Id, Result));
        {error, Code, Message, Data} ->
            emit_error(State, Id, Code, Message, Data)
    end.

base_context(State) ->
    #{
        session_id => <<>>,
        cwd => <<>>,
        mcp_servers => [],
        client_caps => maps:get(client_caps, State),
        conn => self(),
        opts => maps:get(handler_opts, State)
    }.

is_extension_method(<<"_", _/binary>>) -> true;
is_extension_method(<<"$/", _/binary>>) -> true;
is_extension_method(_) -> false.

route_load_session(Id, Params, State) ->
    case acp_protocol:validate_load_session(Params) of
        {error, Message} ->
            emit_error(State, Id, -32602, Message, nil);
        {ok, Session} ->
            SessionId = maps:get(session_id, Session),
            load_session(
                Id,
                SessionId,
                maps:get(cwd, Session),
                maps:get(mcp_servers, Session),
                Session,
                State
            )
    end.

route_resume_session(Id, Params, State) ->
    case acp_protocol:validate_resume_session(Params) of
        {error, Message} ->
            emit_error(State, Id, -32602, Message, nil);
        {ok, Session} ->
            SessionId = maps:get(session_id, Session),
            resume_session(
                Id,
                SessionId,
                maps:get(cwd, Session),
                maps:get(mcp_servers, Session),
                Session,
                State
            )
    end.

route_close_session(Id, Params, State) ->
    case acp_protocol:validate_session_ref(Params) of
        {error, Message} ->
            emit_error(State, Id, -32602, Message, nil);
        {ok, #{session_id := SessionId}} ->
            case is_child_session(SessionId, State) of
                true ->
                    emit_error(
                        State, Id, -32602, <<"Invalid params">>, nil
                    );
                false ->
                    State1 = close_session_state(SessionId, State),
                    emit(State1, acp_protocol:rpc_result(Id, #{}))
            end
    end.

route_list_sessions(Id, Params, State) ->
    case acp_protocol:validate_list_sessions(Params) of
        {error, Message} ->
            emit_error(State, Id, -32602, Message, nil);
        {ok, #{cwd := Cwd, cursor := Cursor}} ->
            Context = #{
                session_id => <<>>,
                cwd => Cwd,
                mcp_servers => [],
                client_caps => maps:get(client_caps, State),
                conn => self(),
                opts => maps:get(handler_opts, State),
                cursor => Cursor
            },
            Handler = maps:get(handler, State),
            case acp_handler:list_sessions(Handler, Context) of
                {ok, Sessions, NextCursor} ->
                    Result0 = #{<<"sessions">> => Sessions},
                    Result =
                        case NextCursor of
                            nil -> Result0;
                            _ -> Result0#{<<"nextCursor">> => NextCursor}
                        end,
                    emit(State, acp_protocol:rpc_result(Id, Result));
                {error, Reason} ->
                    handler_error(State, Id, Reason, nil)
            end
    end.

route_delete_session(Id, Params, State) ->
    case acp_protocol:validate_session_ref(Params) of
        {error, Message} ->
            emit_error(State, Id, -32602, Message, nil);
        {ok, #{session_id := SessionId}} ->
            case is_child_session(SessionId, State) of
                true ->
                    emit_error(
                        State, Id, -32602, <<"Invalid params">>, nil
                    );
                false ->
                    State1 = close_session_state(SessionId, State),
                    Context = session_context(SessionId, <<>>, [], State1),
                    Handler = maps:get(handler, State1),
                    case
                        acp_handler:delete_session(
                            Handler, SessionId, Context
                        )
                    of
                        ok ->
                            emit(
                                State1, acp_protocol:rpc_result(Id, #{})
                            );
                        {error, not_found} ->
                            emit(
                                State1, acp_protocol:rpc_result(Id, #{})
                            );
                        {error, Reason} ->
                            handler_error(State1, Id, Reason, SessionId)
                    end
            end
    end.

route_set_title(Id, Params, State) ->
    case acp_protocol:validate_set_title(Params) of
        {error, Message} ->
            emit_error(State, Id, -32602, Message, nil);
        {ok, #{session_id := SessionId, title := Title}} ->
            case is_child_session(SessionId, State) of
                true ->
                    emit_error(
                        State, Id, -32602, <<"Invalid params">>, nil
                    );
                false ->
                    set_title_result(Id, SessionId, Title, State)
            end
    end.

set_title_result(Id, SessionId, Title, State) ->
    Context = session_context(SessionId, <<>>, [], State),
    Pid =
        case maps:find(SessionId, maps:get(sessions, State)) of
            {ok, SessionPid} -> SessionPid;
            error -> nil
        end,
    Context1 = Context#{session_pid => Pid},
    Handler = maps:get(handler, State),
    case acp_handler:set_title(Handler, SessionId, Title, Context1) of
        {ok, Stored} ->
            emit(
                State,
                acp_protocol:rpc_result(
                    Id, #{<<"title">> => Stored}
                )
            );
        {error, Reason} ->
            handler_error(State, Id, Reason, SessionId)
    end.

route_set_mode(Id, Params, State) ->
    case acp_protocol:validate_set_mode(Params) of
        {error, Message} ->
            emit_error(State, Id, -32602, Message, nil);
        {ok, #{session_id := SessionId, mode_id := ModeId}} ->
            with_session_pid(
                Id,
                SessionId,
                State,
                fun(Pid) ->
                    Handler = maps:get(handler, State),
                    case acp_handler:set_mode(Handler, Pid, ModeId) of
                        {ok, _Actual} ->
                            emit(State, acp_protocol:rpc_result(Id, #{}));
                        {error, Reason} ->
                            handler_error(State, Id, Reason, SessionId)
                    end
                end
            )
    end.

route_set_config_option(Id, Params, State) ->
    case acp_protocol:validate_set_config_option(Params) of
        {error, Message} ->
            emit_error(State, Id, -32602, Message, nil);
        {ok, #{
            session_id := SessionId,
            config_id := ConfigId,
            value := Value
        }} ->
            with_session_pid(
                Id,
                SessionId,
                State,
                fun(Pid) ->
                    Handler = maps:get(handler, State),
                    case
                        acp_handler:set_config_option(
                            Handler, Pid, ConfigId, Value
                        )
                    of
                        {ok, Options} ->
                            emit(
                                State,
                                acp_protocol:rpc_result(
                                    Id,
                                    #{<<"configOptions">> => Options}
                                )
                            );
                        {error, Reason} ->
                            handler_error(State, Id, Reason, SessionId)
                    end
                end
            )
    end.

route_session_options(Id, Params, State) ->
    case acp_protocol:validate_session_options(Params) of
        {error, Message} ->
            emit_error(State, Id, -32602, Message, nil);
        {ok, #{
            cwd := Cwd,
            additional_directories := Dirs,
            session_id := SessionId
        }} ->
            case
                is_binary(SessionId) andalso
                    is_child_session(SessionId, State)
            of
                true ->
                    emit_error(
                        State, Id, -32602, <<"Invalid params">>, nil
                    );
                false ->
                    session_options_result(
                        Id, Cwd, Dirs, SessionId, State
                    )
            end
    end.

session_options_result(Id, Cwd, Dirs, SessionId, State) ->
    Context = #{
        session_id => value_or_empty(SessionId),
        cwd => Cwd,
        mcp_servers => [],
        additional_directories => Dirs,
        client_caps => maps:get(client_caps, State),
        conn => self(),
        opts => maps:get(handler_opts, State)
    },
    Handler = maps:get(handler, State),
    case acp_handler:session_options(Handler, Context) of
        {ok, Options} ->
            emit(State, acp_protocol:rpc_result(Id, Options));
        {error, Reason} ->
            handler_error(State, Id, Reason, SessionId)
    end.

value_or_empty(Value) when is_binary(Value) ->
    Value;
value_or_empty(_) ->
    <<>>.

with_session_pid(Id, SessionId, State, Fun) ->
    case maps:find(SessionId, maps:get(sessions, State)) of
        error ->
            case is_child_session(SessionId, State) of
                true ->
                    emit_error(
                        State, Id, -32602, <<"Invalid params">>, nil
                    );
                false ->
                    emit_error(
                        State,
                        Id,
                        -32002,
                        <<"Resource not found">>,
                        #{<<"sessionId">> => SessionId}
                    )
            end;
        {ok, Pid} ->
            Fun(Pid)
    end.

close_session_state(SessionId, State) ->
    Sessions = maps:get(sessions, State),
    case maps:find(SessionId, Sessions) of
        error ->
            State;
        {ok, Pid} ->
            Handler = maps:get(handler, State),
            _ = acp_handler:cancel_session(Handler, Pid),
            State1 = finish_session_prompt(SessionId, State),
            State2 = cancel_pending_for_session(SessionId, State1),
            _ =
                try
                    gen_server:stop(Pid, shutdown, 2000)
                catch
                    _:_ -> ok
                end,
            Children = maps:filter(
                fun(_ChildId, Info) ->
                    maps:get(parent, Info) =/= SessionId
                end,
                maps:get(child_sessions, State2)
            ),
            State2#{
                sessions := maps:remove(SessionId, Sessions),
                child_sessions := Children,
                cancelled_sessions := maps:remove(
                    SessionId, maps:get(cancelled_sessions, State2)
                )
            }
    end.

finish_session_prompt(SessionId, State) ->
    case maps:find(SessionId, maps:get(session_prompts, State)) of
        error ->
            State;
        {ok, RequestId} ->
            finish_prompt(
                SessionId,
                RequestId,
                {ok, acp_protocol:prompt_result(cancelled)},
                State
            )
    end.

load_session(Id, SessionId, Cwd, McpServers, Session, State) ->
    load_session_with(
        Id,
        SessionId,
        Cwd,
        McpServers,
        Session,
        State,
        fun acp_handler:load_session/2
    ).

resume_session(Id, SessionId, Cwd, McpServers, Session, State) ->
    load_session_with(
        Id,
        SessionId,
        Cwd,
        McpServers,
        Session,
        State,
        fun acp_handler:resume_session/2
    ).

load_session_with(Id, SessionId, Cwd, McpServers, Session, State, Call) ->
    Sessions = maps:get(sessions, State),
    case is_child_session(SessionId, State) of
        true ->
            emit_error(State, Id, -32602, <<"Invalid params">>, nil);
        false ->
            load_session_active_check(
                Id, SessionId, Cwd, McpServers, Session, State, Call, Sessions
            )
    end.

load_session_active_check(
    Id, SessionId, Cwd, McpServers, Session, State, Call, Sessions
) ->
    case maps:is_key(SessionId, Sessions) of
        true ->
            emit_error(
                State,
                Id,
                -32603,
                <<"Session is already active">>,
                nil
            );
        false ->
            Context0 = session_context(SessionId, Cwd, McpServers, State),
            Context = maps:merge(
                Context0,
                maps:without([cwd, mcp_servers, session_id], Session)
            ),
            Handler = maps:get(handler, State),
            case Call(Handler, Context) of
                {ok, Pid, Updates, Extra} ->
                    State1 = State#{
                        sessions := Sessions#{SessionId => Pid}
                    },
                    acp_handler:session_ready(Handler, Pid),
                    State2 = replay_updates(SessionId, Updates, State1),
                    emit(
                        State2,
                        acp_protocol:rpc_result(Id, Extra)
                    );
                {ok, Pid, Extra} when is_pid(Pid), is_map(Extra) ->
                    State1 = State#{
                        sessions := Sessions#{SessionId => Pid}
                    },
                    acp_handler:session_ready(Handler, Pid),
                    emit(State1, acp_protocol:rpc_result(Id, Extra));
                {error, Reason} ->
                    handler_error(State, Id, Reason, SessionId)
            end
    end.

replay_updates(SessionId, Updates, State) ->
    lists:foldl(
        fun(Update, Acc) ->
            emit(
                Acc,
                acp_protocol:rpc_notification(
                    <<"session/update">>,
                    #{
                        <<"sessionId">> => SessionId,
                        <<"update">> => Update
                    }
                )
            )
        end,
        State,
        Updates
    ).

route_prompt(Id, Params, State) ->
    case acp_protocol:validate_prompt(Params) of
        {error, Message} ->
            emit_error(State, Id, -32602, Message, nil);
        {ok, #{
            session_id := SessionId,
            prompt_text := Text,
            blocks := Blocks
        }} ->
            case maps:find(SessionId, maps:get(sessions, State)) of
                error ->
                    case is_child_session(SessionId, State) of
                        true ->
                            emit_error(
                                State, Id, -32602, <<"Invalid params">>, nil
                            );
                        false ->
                            emit_error(
                                State,
                                Id,
                                -32002,
                                <<"Resource not found">>,
                                #{<<"sessionId">> => SessionId}
                            )
                    end;
                {ok, Pid} ->
                    Handler = maps:get(handler, State),
                    case
                        acp_handler:start_prompt(
                            Handler, Pid, Id, Text, Blocks
                        )
                    of
                        ok ->
                            Prompts = maps:get(prompts, State),
                            SessionPrompts = maps:get(session_prompts, State),
                            Cancelled = maps:remove(
                                SessionId, maps:get(cancelled_sessions, State)
                            ),
                            State#{
                                prompts := Prompts#{Id => SessionId},
                                session_prompts :=
                                    SessionPrompts#{SessionId => Id},
                                cancelled_sessions := Cancelled
                            };
                        {error, busy} ->
                            emit_error(
                                State,
                                Id,
                                -32603,
                                <<"Session already has an active prompt">>,
                                nil
                            );
                        {error, Reason} ->
                            emit_error(
                                State, Id, -32603, format_error(Reason), nil
                            )
                    end
            end
    end.

handle_notification(Message, <<"session/cancel">>, State) ->
    case maps:get(<<"params">>, Message, #{}) of
        #{<<"sessionId">> := SessionId} when is_binary(SessionId) ->
            cancel_notification_target(SessionId, State);
        _ ->
            State
    end;
handle_notification(Message, <<"$/cancel_request">>, State) ->
    case maps:get(<<"params">>, Message, #{}) of
        #{<<"requestId">> := RequestId} ->
            case maps:is_key(RequestId, maps:get(pending, State)) of
                true ->
                    cancel_pending_request(RequestId, State);
                false ->
                    case maps:find(RequestId, maps:get(prompts, State)) of
                        {ok, SessionId} -> cancel_session(SessionId, State);
                        error -> State
                    end
            end;
        _ ->
            State
    end;
handle_notification(Message, Method, State) when is_binary(Method) ->
    case is_extension_method(Method) of
        true ->
            Handler = maps:get(handler, State),
            Params = maps:get(<<"params">>, Message, #{}),
            _ = acp_handler:handle_extension_notification(
                Handler, Method, Params, base_context(State)
            ),
            State;
        false ->
            State
    end;
handle_notification(_Message, _Method, State) ->
    State.

handle_response(Message, State) ->
    Id = maps:get(<<"id">>, Message),
    Pending = maps:get(pending, State),
    case maps:find(Id, Pending) of
        error ->
            State;
        {ok, Entry} ->
            cancel_timer(maps:get(timer, Entry)),
            reply_entry(Entry, response_reply(Message)),
            State#{pending := maps:remove(Id, Pending)}
    end.

response_reply(#{<<"error">> := Error}) when is_map(Error) ->
    Code =
        case maps:get(<<"code">>, Error, -32603) of
            C when is_integer(C) -> C;
            _ -> -32603
        end,
    Message = error_message(Error),
    Data = maps:get(<<"data">>, Error, nil),
    case Code of
        -32800 ->
            {error, cancelled};
        _ when Data =:= nil; Data =:= null ->
            {error, {Code, Message}};
        _ ->
            {error, {Code, Message, Data}}
    end;
response_reply(#{<<"result">> := Result}) ->
    {ok, Result};
response_reply(_Message) ->
    {error, invalid_response}.

error_message(Error) ->
    case maps:get(<<"message">>, Error, nil) of
        Message when is_binary(Message) -> Message;
        _ -> <<"Client request failed">>
    end.

create_session(Session, State) ->
    SessionId = new_session_id(),
    Cwd = maps:get(cwd, Session),
    McpServers = maps:get(mcp_servers, Session),
    Context0 = session_context(SessionId, Cwd, McpServers, State),
    Context = maps:merge(
        Context0,
        maps:without(
            [cwd, mcp_servers, session_id], Session
        )
    ),
    Handler = maps:get(handler, State),
    case acp_handler:new_session(Handler, Context) of
        {ok, Pid, Extra} ->
            Sessions = maps:get(sessions, State),
            acp_handler:session_ready(Handler, Pid),
            {ok, SessionId, Extra, State#{
                sessions := Sessions#{SessionId => Pid}
            }};
        {error, Reason} ->
            {error, Reason}
    end.

session_context(SessionId, Cwd, McpServers, State) ->
    #{
        session_id => SessionId,
        cwd => Cwd,
        mcp_servers => McpServers,
        client_caps => maps:get(client_caps, State),
        conn => self(),
        opts => maps:get(handler_opts, State)
    }.

new_session_id() ->
    Timestamp = integer_to_binary(erlang:system_time(microsecond)),
    Unique = integer_to_binary(erlang:unique_integer([positive])),
    <<"sess_", Timestamp/binary, "_", Unique/binary>>.

finish_prompt(SessionId, RequestId, Outcome, State) ->
    Prompts = maps:get(prompts, State),
    SessionPrompts = maps:get(session_prompts, State),
    case maps:find(RequestId, Prompts) of
        error ->
            State;
        {ok, SessionId} ->
            State1 = State#{
                prompts := maps:remove(RequestId, Prompts),
                session_prompts := remove_session_prompt(
                    SessionId, RequestId, SessionPrompts
                ),
                cancelled_sessions := maps:remove(
                    SessionId, maps:get(cancelled_sessions, State)
                )
            },
            Response =
                case Outcome of
                    {ok, Result} ->
                        acp_protocol:rpc_result(RequestId, Result);
                    {error, Code, Message, Data} ->
                        acp_protocol:rpc_error(
                            RequestId, Code, Message, Data
                        )
                end,
            emit(State1, Response)
    end.

remove_session_prompt(SessionId, RequestId, SessionPrompts) ->
    case maps:find(SessionId, SessionPrompts) of
        {ok, RequestId} -> maps:remove(SessionId, SessionPrompts);
        _ -> SessionPrompts
    end.

emit_session_update(SessionId, Update, State) ->
    Caps = maps:get(client_caps, State),
    case update_allowed(Update, Caps) of
        false ->
            State;
        true ->
            Known =
                maps:is_key(SessionId, maps:get(sessions, State)) orelse
                    maps:is_key(SessionId, maps:get(child_sessions, State)),
            case Known of
                false ->
                    State;
                true ->
                    State1 = maybe_register_child(SessionId, Update, State),
                    Notification = acp_protocol:rpc_notification(
                        <<"session/update">>,
                        #{
                            <<"sessionId">> => SessionId,
                            <<"update">> => Update
                        }
                    ),
                    emit(State1, Notification)
            end
    end.

cancel_notification_target(SessionId, State) ->
    case maps:find(SessionId, maps:get(sessions, State)) of
        {ok, _Pid} ->
            cancel_session(SessionId, State);
        error ->
            case maps:find(SessionId, maps:get(child_sessions, State)) of
                {ok, #{parent := ParentId}} ->
                    case maps:find(ParentId, maps:get(sessions, State)) of
                        {ok, ParentPid} ->
                            Handler = maps:get(handler, State),
                            _ = acp_handler:cancel_child(
                                Handler, SessionId, ParentPid
                            ),
                            State;
                        error ->
                            State
                    end;
                error ->
                    State
            end
    end.

is_child_session(SessionId, State) ->
    maps:is_key(SessionId, maps:get(child_sessions, State)).

update_allowed(Update, Caps) when is_map(Update) ->
    Type = maps:get(<<"sessionUpdate">>, Update, undefined),
    case Type of
        <<"notice">> -> maps:get(notices, Caps, false);
        <<"compaction_update">> -> maps:get(compaction, Caps, false);
        <<"compaction_summary_chunk">> -> maps:get(compaction, Caps, false);
        <<"subagent_update">> -> maps:get(subagents, Caps, false);
        <<"session_message">> -> maps:get(subagents, Caps, false);
        <<"session_message_chunk">> -> maps:get(subagents, Caps, false);
        <<"plan_update">> -> maps:get(plan, Caps, false);
        <<"plan_removed">> -> maps:get(plan, Caps, false);
        _ -> true
    end;
update_allowed(_Update, _Caps) ->
    true.

maybe_register_child(
    ParentId, #{<<"sessionUpdate">> := <<"subagent_update">>} = Update, State
) ->
    ChildId = maps:get(<<"sessionId">>, Update, nil),
    Children = maps:get(child_sessions, State),
    Sessions = maps:get(sessions, State),
    case
        is_binary(ChildId) andalso ChildId =/= ParentId andalso
            maps:is_key(ParentId, Sessions) andalso
            not maps:is_key(ChildId, Sessions)
    of
        true ->
            State#{
                child_sessions := Children#{
                    ChildId => #{parent => ParentId}
                }
            };
        false ->
            State
    end;
maybe_register_child(_ParentId, _Update, State) ->
    State.

cancel_session(SessionId, State) ->
    case maps:find(SessionId, maps:get(sessions, State)) of
        error ->
            State;
        {ok, Pid} ->
            Handler = maps:get(handler, State),
            _ = acp_handler:cancel_session(Handler, Pid),
            Cancelled = (maps:get(cancelled_sessions, State))#{
                SessionId => true
            },
            cancel_pending_for_session(
                SessionId, State#{cancelled_sessions := Cancelled}
            )
    end.

cancel_pending_request(RequestId, State) ->
    Pending = maps:get(pending, State),
    case maps:find(RequestId, Pending) of
        error ->
            State;
        {ok, Entry} ->
            cancel_timer(maps:get(timer, Entry)),
            reply_entry(Entry, {error, cancelled}),
            State#{pending := maps:remove(RequestId, Pending)}
    end.

cancel_pending_for_session(SessionId, State) ->
    Pending = maps:get(pending, State),
    {Matched, Kept} = maps:fold(
        fun(RequestId, Entry, {Matches, Rest}) ->
            case maps:get(session_id, Entry) =:= SessionId of
                true ->
                    cancel_timer(maps:get(timer, Entry)),
                    {[{RequestId, Entry} | Matches], Rest};
                false ->
                    {Matches, Rest#{RequestId => Entry}}
            end
        end,
        {[], #{}},
        Pending
    ),
    State1 = State#{pending := Kept},
    lists:foldl(
        fun({RequestId, Entry}, Acc) ->
            CancelNotification = acp_protocol:rpc_notification(
                <<"$/cancel_request">>,
                #{<<"requestId">> => RequestId}
            ),
            Acc1 = emit(Acc, CancelNotification),
            reply_entry(Entry, {error, cancelled}),
            Acc1
        end,
        State1,
        Matched
    ).

handle_exit(Pid, Reason, State) ->
    case find_session_by_pid(Pid, maps:get(sessions, State)) of
        error ->
            maybe_log_exit(Pid, Reason),
            State;
        {ok, SessionId} ->
            Sessions = maps:remove(SessionId, maps:get(sessions, State)),
            SessionPrompts = maps:get(session_prompts, State),
            {PromptId, SessionPrompts1} =
                case maps:find(SessionId, SessionPrompts) of
                    {ok, RequestId} ->
                        {RequestId, maps:remove(SessionId, SessionPrompts)};
                    error ->
                        {nil, SessionPrompts}
                end,
            Prompts =
                case PromptId of
                    nil -> maps:get(prompts, State);
                    _ -> maps:remove(PromptId, maps:get(prompts, State))
                end,
            State1 = State#{
                sessions := Sessions,
                prompts := Prompts,
                session_prompts := SessionPrompts1,
                cancelled_sessions := maps:remove(
                    SessionId, maps:get(cancelled_sessions, State)
                )
            },
            State2 = cancel_pending_for_session(
                SessionId, reply_session_exit(PromptId, Reason, State1)
            ),
            maybe_log_exit(Pid, Reason),
            State2
    end.

reply_session_exit(nil, _Reason, State) ->
    State;
reply_session_exit(RequestId, Reason, State) ->
    Message = <<
        "Session terminated: ", (format_error(Reason))/binary
    >>,
    emit_error(State, RequestId, -32603, Message, nil).

find_session_by_pid(Pid, Sessions) ->
    maps:fold(
        fun
            (SessionId, SessionPid, _Acc) when SessionPid =:= Pid ->
                {ok, SessionId};
            (_SessionId, _SessionPid, Acc) ->
                Acc
        end,
        error,
        Sessions
    ).

maybe_log_exit(_Pid, normal) ->
    ok;
maybe_log_exit(_Pid, shutdown) ->
    ok;
maybe_log_exit(Pid, Reason) ->
    io:format(
        standard_error,
        "ACP session process ~p exited: ~p~n",
        [Pid, Reason]
    ),
    ok.

reply_entry(Entry, Reply) ->
    gen_server:reply(maps:get(from, Entry), Reply),
    ok.

schedule_timeout(infinity, _RequestId) ->
    nil;
schedule_timeout(Timeout, RequestId) when is_integer(Timeout) ->
    erlang:send_after(Timeout, self(), {client_timeout, RequestId}).

cancel_timer(nil) ->
    ok;
cancel_timer(Timer) ->
    _ = erlang:cancel_timer(Timer),
    ok.

invalid_request(Message, State) ->
    Id =
        case maps:find(<<"id">>, Message) of
            {ok, Value} ->
                case valid_id(Value) of
                    true -> Value;
                    false -> null
                end;
            error ->
                null
        end,
    emit_error(State, Id, -32600, <<"Invalid request">>, nil).

valid_id(Id) when
    is_binary(Id); is_integer(Id); is_float(Id); Id =:= null
->
    true;
valid_id(_Id) ->
    false.

emit(State, Message) ->
    Line = acp_protocol:encode(Message),
    Writer = maps:get(writer, State),
    Writer(Line),
    State.

emit_error(State, Id, Code, Message, Data) ->
    emit(State, acp_protocol:rpc_error(Id, Code, Message, Data)).

handler_error(State, Id, Reason, SessionId) ->
    case Reason of
        auth_required ->
            emit_error(
                State,
                Id,
                -32000,
                <<"Authentication required">>,
                nil
            );
        method_not_found ->
            emit_error(State, Id, -32601, <<"Method not found">>, nil);
        not_found ->
            Data =
                case is_binary(SessionId) of
                    true -> #{<<"sessionId">> => SessionId};
                    false -> nil
                end,
            emit_error(
                State, Id, -32002, <<"Resource not found">>, Data
            );
        invalid_params ->
            emit_error(State, Id, -32602, <<"Invalid params">>, nil);
        {invalid_params, Message} when is_binary(Message) ->
            emit_error(State, Id, -32602, Message, nil);
        _ ->
            emit_error(State, Id, -32603, format_error(Reason), nil)
    end.

format_error(Reason) when is_binary(Reason) ->
    Reason;
format_error(Reason) ->
    unicode:characters_to_binary(io_lib:format("~p", [Reason])).

default_writer(Line) ->
    _ = file:write(standard_io, [Line, <<"\n">>]),
    ok.
