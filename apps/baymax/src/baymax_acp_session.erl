-module(baymax_acp_session).

-behaviour(gen_server).

-export([
    start_link/1,
    start_prompt/3,
    start_prompt_content/4,
    session_ready/1,
    cancel/1,
    set_mode/2,
    set_config_option/3,
    set_title/2,
    modes/0,
    modes_state/1,
    config_options/1,
    config_options/2,
    normalize_title/1,
    valid_mode/1,
    init/1,
    handle_call/3,
    handle_cast/2,
    handle_info/2,
    terminate/2
]).

-spec start_link(map()) -> {ok, pid()} | {error, term()} | ignore.
-spec start_prompt(pid(), term(), binary()) ->
    ok | {error, term()}.
-spec start_prompt_content(pid(), term(), binary(), [map()]) ->
    ok | {error, term()}.
-spec session_ready(pid()) -> ok.
-spec cancel(pid()) -> ok.
-spec set_mode(pid(), binary()) -> {ok, binary()} | {error, term()}.
-spec set_config_option(pid(), binary(), binary() | boolean()) ->
    {ok, [map()]} | {error, term()}.
-spec set_title(pid(), binary()) -> {ok, binary()} | {error, term()}.
-spec modes() -> [map()].
-spec modes_state(binary()) -> map().
-spec config_options(binary()) -> [map()].
-spec config_options(binary(), map()) -> [map()].
-spec normalize_title(term()) -> {ok, binary()} | {error, term()}.
-spec valid_mode(binary()) -> boolean().
-spec init(map()) -> {ok, map()} | {stop, term()}.
-spec handle_call(term(), {pid(), term()}, map()) ->
    {reply, term(), map()} | {noreply, map()}.
-spec handle_cast(term(), map()) -> {noreply, map()}.
-spec handle_info(term(), map()) ->
    {noreply, map()} | {stop, term(), map()}.
-spec terminate(term(), map()) -> ok.

start_link(Opts) ->
    gen_server:start_link(?MODULE, Opts, []).

start_prompt(Session, RequestId, Text) ->
    gen_server:call(Session, {start_prompt, RequestId, Text}, infinity).

start_prompt_content(Session, RequestId, Text, Blocks) ->
    gen_server:call(
        Session, {start_prompt, RequestId, Text, Blocks}, infinity
    ).

session_ready(Session) ->
    gen_server:cast(Session, emit_initial).

cancel(Session) ->
    gen_server:call(Session, cancel, infinity).

set_mode(Session, ModeId) ->
    session_request(Session, {set_mode, ModeId}).

set_config_option(Session, ConfigId, Value) ->
    session_request(Session, {set_config_option, ConfigId, Value}).

set_title(Session, Title) ->
    session_request(Session, {set_title, Title}).

session_request(Session, Request) ->
    try
        gen_server:call(Session, Request, infinity)
    catch
        exit:_ -> {error, unavailable}
    end.

modes() ->
    [
        #{
            <<"id">> => <<"ask">>,
            <<"name">> => <<"Ask">>,
            <<"description">> =>
                <<"Request permission before writing files or running commands">>
        },
        #{
            <<"id">> => <<"code">>,
            <<"name">> => <<"Code">>,
            <<"description">> =>
                <<"Write files and run commands without asking">>
        },
        #{
            <<"id">> => <<"readonly">>,
            <<"name">> => <<"Read only">>,
            <<"description">> =>
                <<"Inspect the workspace without writing or running commands">>
        }
    ].

modes_state(ModeId) ->
    #{
        <<"currentModeId">> => ModeId,
        <<"availableModes">> => modes()
    }.

config_options(ModeId) ->
    config_options(ModeId, #{}).

config_options(ModeId, Caps) ->
    ModeOption = #{
        <<"id">> => <<"mode">>,
        <<"name">> => <<"Session Mode">>,
        <<"description">> =>
            <<"Controls how the agent requests permission">>,
        <<"category">> => <<"mode">>,
        <<"type">> => <<"select">>,
        <<"currentValue">> => ModeId,
        <<"options">> => [
            #{
                <<"value">> => Id,
                <<"name">> => Name,
                <<"description">> => Description
            }
         || #{
                <<"id">> := Id,
                <<"name">> := Name,
                <<"description">> := Description
            } <- modes()
        ]
    },
    case maps:get(config_boolean, Caps, false) of
        true ->
            [
                ModeOption,
                #{
                    <<"id">> => <<"auto_approve">>,
                    <<"name">> => <<"Auto-approve">>,
                    <<"description">> =>
                        <<"Write files and run commands without asking">>,
                    <<"type">> => <<"boolean">>,
                    <<"currentValue">> => ModeId =:= <<"code">>
                }
            ];
        false ->
            [ModeOption]
    end.

valid_mode(ModeId) ->
    lists:any(
        fun(#{<<"id">> := Id}) -> Id =:= ModeId end,
        modes()
    ).

normalize_title(Title) when is_binary(Title) ->
    case unicode:characters_to_list(Title) of
        Chars when is_list(Chars) ->
            Joined = string:join(
                string:lexemes(Chars, " \t\r\n"), " "
            ),
            collapse_binary(iolist_to_binary(Joined));
        _ ->
            {error, invalid_params}
    end;
normalize_title(_Title) ->
    {error, invalid_params}.

collapse_binary(Collapsed) ->
    case byte_size(Collapsed) of
        0 ->
            {error, invalid_params};
        Size when Size > 120 ->
            {ok, binary_part(Collapsed, 0, 120)};
        _ ->
            {ok, Collapsed}
    end.

init(Opts) ->
    process_flag(trap_exit, true),
    SessionId = maps:get(session_id, Opts),
    Cwd = maps:get(cwd, Opts),
    Conn = maps:get(conn, Opts),
    Caps = maps:get(
        client_caps, Opts, acp_protocol:normalize_client_caps(#{})
    ),
    {Model, StreamFn} =
        case maps:get(provider, Opts, undefined) of
            undefined -> baymax_config:make_provider();
            Provider -> Provider
        end,
    SystemPrompt = build_system_prompt(
        maps:get(system_prompt, Opts, nil)
    ),
    Mode = initial_mode(Opts),
    Title = maps:get(title, Opts, nil),
    LoadedMessages = maps:get(messages, Opts, []),
    StoreDir = maps:get(store_dir, Opts, false),
    McpServers = maps:get(mcp_servers, Opts, []),
    {ok, McpPids, McpTools, McpNotices} =
        baymax_mcp:start_servers(McpServers, Cwd),
    Bridge = #{
        conn => Conn,
        session_id => SessionId,
        cwd => Cwd,
        client_caps => Caps
    },
    BaseTools = baymax_acp_tools:build(Bridge) ++ McpTools,
    SubOpts = #{
        model => Model,
        stream_fn => StreamFn,
        system_prompt => SystemPrompt
    },
    Tools =
        case maps:get(subagents, Caps, false) of
            true ->
                BaseTools ++ [baymax_subagent:create(Bridge, SubOpts)];
            false ->
                BaseTools
        end,
    Self = self(),
    Before =
        fun(HookContext, Signal) ->
            before_tool_call(Self, HookContext, Signal)
        end,
    AgentOpts = [
        {system_prompt, SystemPrompt},
        {model, Model},
        {stream_fn, StreamFn},
        {tools, Tools},
        {messages, LoadedMessages},
        {before_tool_call, Before},
        {max_turns, maps:get(max_turns, Opts, 100)}
    ],
    case pi_agent:start_link(AgentOpts) of
        {ok, Agent} ->
            _Unsubscribe = pi_agent:subscribe(Agent, self()),
            {ok, #{
                session_id => SessionId,
                cwd => Cwd,
                conn => Conn,
                client_caps => Caps,
                store_dir => StoreDir,
                mode => Mode,
                title => Title,
                model => Model,
                stream_fn => StreamFn,
                mcp_pids => McpPids,
                pending_notices => McpNotices,
                agent => Agent,
                active_prompt => nil,
                tool_contexts => #{},
                next_tool_id => count_tool_calls(LoadedMessages) + 1,
                streamed_text => false,
                streamed_thinking => false,
                next_message_id => 1,
                stream_message_id => nil,
                last_stop_reason => nil,
                last_error => nil
            }};
        Other ->
            {stop, Other}
    end.

handle_call({prepare_tool_call, Call, Args}, _From, State) ->
    {Ctx, State1} = ensure_tool_context(Call, Args, State),
    Reply = #{
        conn => maps:get(conn, State1),
        session_id => maps:get(session_id, State1),
        acp_id => maps:get(acp_id, Ctx),
        fields => maps:get(fields, Ctx),
        mode => maps:get(mode, State1)
    },
    {reply, {ok, Reply}, State1};
handle_call({start_prompt, RequestId, Text}, From, State) ->
    handle_start_prompt(RequestId, Text, [], From, State);
handle_call({start_prompt, RequestId, Text, Blocks}, From, State) ->
    handle_start_prompt(RequestId, Text, Blocks, From, State);
handle_call(cancel, _From, State) ->
    case maps:get(active_prompt, State) of
        nil ->
            {reply, ok, State};
        #{kind := compact, signal := Signal} = Prompt ->
            pi_signal:abort(Signal),
            State1 = State#{
                active_prompt := Prompt#{cancelled := true}
            },
            {reply, ok, State1};
        Prompt ->
            State1 = State#{
                active_prompt := Prompt#{cancelled := true}
            },
            _ =
                try
                    pi_agent:abort(maps:get(agent, State1))
                catch
                    _:_ -> ok
                end,
            {reply, ok, State1}
    end;
handle_call({set_mode, ModeId}, _From, State) when is_binary(ModeId) ->
    case valid_mode(ModeId) of
        false ->
            {reply, {error, {invalid_params, <<"Unknown mode">>}}, State};
        true ->
            State1 = State#{mode := ModeId},
            _ = persist(State1),
            {reply, {ok, ModeId}, State1}
    end;
handle_call({set_config_option, <<"mode">>, Value}, _From, State) when
    is_binary(Value)
->
    Caps = maps:get(client_caps, State),
    case valid_mode(Value) of
        false ->
            {reply, {error, {invalid_params, <<"Unknown mode">>}}, State};
        true ->
            State1 = State#{mode := Value},
            _ = persist(State1),
            {reply, {ok, config_options(Value, Caps)}, State1}
    end;
handle_call({set_config_option, <<"auto_approve">>, Value}, _From, State) when
    is_boolean(Value)
->
    Caps = maps:get(client_caps, State),
    case maps:get(config_boolean, Caps, false) of
        false ->
            {reply, {error, {invalid_params, <<"Unknown config option">>}},
                State};
        true ->
            Mode0 = maps:get(mode, State),
            Mode =
                case {Value, Mode0} of
                    {true, _} -> <<"code">>;
                    {false, <<"code">>} -> <<"ask">>;
                    {false, _} -> Mode0
                end,
            State1 = State#{mode := Mode},
            _ = persist(State1),
            {reply, {ok, config_options(Mode, Caps)}, State1}
    end;
handle_call({set_config_option, _ConfigId, _Value}, _From, State) ->
    {reply, {error, {invalid_params, <<"Unknown config option">>}}, State};
handle_call({set_title, Title}, _From, State) when is_binary(Title) ->
    case normalize_title(Title) of
        {ok, Normalized} ->
            State1 = State#{title := Normalized},
            _ = persist(State1),
            {reply, {ok, Normalized}, State1};
        {error, Reason} ->
            {reply, {error, Reason}, State}
    end;
handle_call({set_mode, _ModeId}, _From, State) ->
    {reply, {error, {invalid_params, <<"Unknown mode">>}}, State};
handle_call({set_title, _Title}, _From, State) ->
    {reply, {error, invalid_params}, State};
handle_call({command_done, RequestId}, _From, State) ->
    case maps:get(active_prompt, State) of
        #{request_id := RequestId} ->
            State1 = State#{
                active_prompt := nil,
                tool_contexts := #{},
                streamed_text := false,
                streamed_thinking := false
            },
            _ = persist(State1),
            {reply, ok, State1};
        _ ->
            {reply, ok, State}
    end;
handle_call(_Request, _From, State) ->
    {reply, {error, unknown_call}, State}.

handle_start_prompt(RequestId, Text, Blocks, _From, State) ->
    case maps:get(active_prompt, State) of
        nil ->
            case parse_command(Text) of
                {command, <<"help">>} ->
                    respond_command(RequestId, help_text(State), State);
                {command, <<"status">>} ->
                    respond_command(RequestId, status_text(State), State);
                {command, <<"compact">>} ->
                    start_compact_command(RequestId, State);
                _ ->
                    start_agent_prompt(RequestId, Text, Blocks, State)
            end;
        _Prompt ->
            {reply, {error, busy}, State}
    end.

start_agent_prompt(RequestId, Text, Blocks, State) ->
    Agent = maps:get(agent, State),
    Message = prompt_message(Text, Blocks),
    try pi_agent:prompt_message(Agent, Message) of
        ok ->
            Prompt = #{request_id => RequestId, cancelled => false},
            State1 = State#{
                active_prompt := Prompt,
                tool_contexts := #{},
                streamed_text := false,
                streamed_thinking := false,
                last_stop_reason := nil,
                last_error := nil
            },
            {reply, ok, State1};
        {error, Reason} ->
            {reply, {error, format_error(Reason)}, State};
        Other ->
            {reply, {error, format_error(Other)}, State}
    catch
        Class:Reason ->
            {reply, {error, format_reason(Class, Reason)}, State}
    end.

respond_command(RequestId, Text, State) ->
    MessageId = <<
        "msg_command_",
        (integer_to_binary(erlang:unique_integer([positive])))/binary
    >>,
    send_update(
        State, acp_updates:agent_message_chunk(Text, MessageId)
    ),
    acp:prompt_done(
        maps:get(conn, State),
        maps:get(session_id, State),
        RequestId,
        {ok, acp_protocol:prompt_result(end_turn)}
    ),
    {reply, ok, State}.

start_compact_command(RequestId, State) ->
    Caps = maps:get(client_caps, State),
    case maps:get(compaction, Caps, false) of
        false ->
            respond_command(
                RequestId,
                <<"Context compaction is not supported by this client.">>,
                State
            );
        true ->
            case current_messages(maps:get(agent, State)) of
                {ok, [_ | [_ | _]] = Messages} ->
                    CompactionId = <<
                        "cmp_",
                        (integer_to_binary(
                            erlang:unique_integer([positive])
                        ))/binary
                    >>,
                    Signal = pi_signal:create(),
                    Prompt = #{
                        request_id => RequestId,
                        cancelled => false,
                        kind => compact,
                        compaction_id => CompactionId,
                        signal => Signal
                    },
                    State1 = State#{active_prompt := Prompt},
                    spawn_compaction_worker(
                        State1, Messages, CompactionId, RequestId, Signal
                    ),
                    {reply, ok, State1};
                _ ->
                    respond_command(
                        RequestId,
                        <<"Nothing to compact yet.">>,
                        State
                    )
            end
    end.

spawn_compaction_worker(State, Messages, CompactionId, RequestId, Signal) ->
    Conn = maps:get(conn, State),
    SessionId = maps:get(session_id, State),
    Agent = maps:get(agent, State),
    Model = maps:get(model, State),
    StreamFn = maps:get(stream_fn, State),
    SessionPid = self(),
    _ = spawn(fun() ->
        compact_worker(
            Conn,
            SessionId,
            SessionPid,
            Agent,
            Model,
            StreamFn,
            Messages,
            CompactionId,
            RequestId,
            Signal
        )
    end),
    ok.

compact_worker(
    Conn,
    SessionId,
    SessionPid,
    Agent,
    Model,
    StreamFn,
    Messages,
    CompactionId,
    RequestId,
    Signal
) ->
    _ = acp:session_update_sync(
        Conn,
        SessionId,
        acp_updates:compaction_update(CompactionId, <<"in_progress">>)
    ),
    Outcome = summarize_messages(StreamFn, Model, Messages, Signal),
    case Outcome of
        {ok, Summary} ->
            case pi_signal:aborted(Signal) of
                true ->
                    finish_compaction(
                        Conn,
                        SessionId,
                        SessionPid,
                        RequestId,
                        CompactionId,
                        cancelled,
                        <<"Compaction cancelled">>,
                        nil
                    );
                false ->
                    NewMessages = compacted_messages(Messages, Summary),
                    _ =
                        try
                            pi_agent:set_messages(Agent, NewMessages)
                        catch
                            _:_ -> ok
                        end,
                    finish_compaction(
                        Conn,
                        SessionId,
                        SessionPid,
                        RequestId,
                        CompactionId,
                        completed,
                        nil,
                        Summary
                    )
            end;
        {cancelled, Message} ->
            finish_compaction(
                Conn,
                SessionId,
                SessionPid,
                RequestId,
                CompactionId,
                cancelled,
                Message,
                nil
            );
        {error, Message} ->
            finish_compaction(
                Conn,
                SessionId,
                SessionPid,
                RequestId,
                CompactionId,
                failed,
                Message,
                nil
            )
    end.

finish_compaction(
    Conn,
    SessionId,
    SessionPid,
    RequestId,
    CompactionId,
    Status,
    ErrorMessage,
    Summary
) ->
    Fields0 = #{},
    Fields1 =
        case ErrorMessage of
            Msg when is_binary(Msg), Msg =/= <<>> ->
                Fields0#{<<"error">> => Msg};
            _ ->
                Fields0
        end,
    Fields =
        case Summary of
            Text when is_binary(Text), Text =/= <<>> ->
                Fields1#{
                    <<"summary">> => [acp_protocol:text_content(Text)]
                };
            _ ->
                Fields1
        end,
    _ = acp:session_update_sync(
        Conn,
        SessionId,
        acp_updates:compaction_update(CompactionId, Status, Fields)
    ),
    Outcome =
        case Status of
            completed ->
                {ok, acp_protocol:prompt_result(end_turn)};
            cancelled ->
                {ok, acp_protocol:prompt_result(cancelled)};
            failed ->
                {error, -32603,
                    default_binary(
                        ErrorMessage, <<"Compaction failed">>
                    ),
                    nil}
        end,
    _ =
        try
            gen_server:call(SessionPid, {command_done, RequestId}, 5000)
        catch
            _:_ -> ok
        end,
    acp:prompt_done(Conn, SessionId, RequestId, Outcome),
    ok.

summarize_messages(StreamFn, Model, Messages, Signal) ->
    Transcript = format_transcript(Messages),
    Context = #{
        messages => [
            pi_message:system(
                <<"You summarize a coding agent conversation for context compaction. ",
                    "Write a concise but complete summary preserving user goals, ",
                    "decisions, file paths, commands, tool results and open tasks. ",
                    "Output only the summary markdown.">>
            ),
            pi_message:user(<<
                "Summarize this conversation:\n"
                "\n",
                Transcript/binary
            >>)
        ],
        tools => []
    },
    Emit = fun(_Event) -> ok end,
    try
        Message = StreamFn(Model, Context, #{signal => Signal}, Emit),
        case maps:get(stop_reason, Message, stop) of
            aborted ->
                {cancelled, <<"Compaction cancelled">>};
            error ->
                {
                    error,
                    default_binary(
                        maps:get(error_message, Message, nil),
                        <<"Compaction model request failed">>
                    )
                };
            _ ->
                Text = join_parts(maps:get(content, Message, []), text),
                case string:trim(Text) of
                    <<>> ->
                        {error, <<"Model returned an empty summary">>};
                    Summary ->
                        {ok, Summary}
                end
        end
    catch
        Class:Reason ->
            {
                error,
                default_binary(
                    unicode:characters_to_binary(
                        io_lib:format("~p:~p", [Class, Reason])
                    ),
                    <<"Compaction failed">>
                )
            }
    end.

format_transcript(Messages) ->
    Lines = lists:filtermap(
        fun(Message) ->
            Type = maps:get(type, Message, undefined),
            case Type of
                system ->
                    false;
                _ ->
                    Text = pi_message:text(Message),
                    Line = iolist_to_binary([
                        atom_to_binary(Type, utf8),
                        <<": ">>,
                        truncate_binary(Text, 2000)
                    ]),
                    {true, Line}
            end
        end,
        Messages
    ),
    truncate_binary(
        iolist_to_binary(
            lists:join(
                <<
                    "\n"
                    "\n"
                >>,
                Lines
            )
        ),
        40000
    ).

compacted_messages(Messages, Summary) ->
    SummaryMessage = pi_message:user(<<
        "[Compacted conversation summary]\n"
        "\n",
        Summary/binary
    >>),
    case Messages of
        [#{type := system} = System | _Rest] ->
            [System, SummaryMessage];
        _ ->
            [SummaryMessage]
    end.

default_binary(Value, _Default) when is_binary(Value), Value =/= <<>> ->
    Value;
default_binary(_Value, Default) ->
    Default.

allocate_message_id(State) ->
    Next = maps:get(next_message_id, State, 1),
    Id = <<
        "msg_agent_", (integer_to_binary(Next))/binary
    >>,
    {Id, State#{next_message_id := Next + 1}}.

parse_command(Text) ->
    Trimmed = string:trim(Text),
    case Trimmed of
        <<"/", Rest/binary>> ->
            [Head | _] = binary:split(Rest, <<" ">>, [global]),
            Command = string:trim(Head),
            {command, string:lowercase(Command)};
        _ ->
            not_command
    end.

help_text(_State) ->
    <<"Available commands:\n", "- /help: show this command list\n",
        "- /status: show session mode, model, working directory and MCP servers\n",
        "- /compact: summarize and compact the conversation history\n"
        "\n",
        "Use the update_plan tool to report plans and ask_user to ask structured questions.">>.

status_text(State) ->
    Mode = maps:get(mode, State),
    ModelId = maps:get(model_id, maps:get(model, State), <<"unknown">>),
    Cwd = maps:get(cwd, State),
    McpCount = length(maps:get(mcp_pids, State, [])),
    Title =
        case maps:get(title, State, nil) of
            T when is_binary(T) -> T;
            _ -> <<"(untitled)">>
        end,
    iolist_to_binary([
        <<"Session status\n">>,
        <<"- Title: ">>,
        Title,
        <<
            "\n"
            "- Mode: "
        >>,
        Mode,
        <<
            "\n"
            "- Model: "
        >>,
        ModelId,
        <<
            "\n"
            "- Working directory: "
        >>,
        Cwd,
        <<
            "\n"
            "- MCP servers: "
        >>,
        integer_to_binary(McpCount)
    ]).

send_available_commands(State) ->
    Caps = maps:get(client_caps, State),
    Base = [
        #{
            <<"name">> => <<"help">>,
            <<"description">> => <<"Show available slash commands">>
        },
        #{
            <<"name">> => <<"status">>,
            <<"description">> => <<"Show session status and configuration">>
        }
    ],
    Commands =
        case maps:get(compaction, Caps, false) of
            true ->
                Base ++
                    [
                        #{
                            <<"name">> => <<"compact">>,
                            <<"description">> =>
                                <<"Summarize and compact the conversation context">>
                        }
                    ];
            false ->
                Base
        end,
    send_update(
        State, acp_updates:available_commands_update(Commands)
    ),
    State.

send_pending_notices(State) ->
    Caps = maps:get(client_caps, State),
    Notices = maps:get(pending_notices, State, []),
    case maps:get(notices, Caps, false) of
        true ->
            lists:foreach(
                fun({Severity, Title, Description}) ->
                    send_update(
                        State,
                        acp_updates:notice_update(
                            Severity, Title, Description
                        )
                    )
                end,
                Notices
            ),
            State#{pending_notices := []};
        false ->
            State#{pending_notices := []}
    end.

prompt_message(Text, []) ->
    pi_message:user(Text);
prompt_message(Text, Blocks) ->
    Parts = lists:flatmap(fun block_parts/1, Blocks),
    case Parts of
        [] -> pi_message:user(Text);
        _ -> pi_message:user_parts(Parts)
    end.

block_parts(#{<<"type">> := <<"text">>, <<"text">> := Text}) when
    is_binary(Text)
->
    [{text, Text}];
block_parts(#{<<"type">> := <<"image">>} = Block) ->
    media_parts(image, Block);
block_parts(#{<<"type">> := <<"audio">>} = Block) ->
    media_parts(audio, Block);
block_parts(Block) ->
    case acp_protocol:prompt_text([Block]) of
        {ok, Text} when Text =/= <<>> -> [{text, Text}];
        _ -> []
    end.

media_parts(Kind, Block) ->
    Mime = maps:get(<<"mimeType">>, Block, <<>>),
    Data = maps:get(<<"data">>, Block, <<>>),
    try base64:decode(Data) of
        Raw -> [{Kind, Raw, Mime}]
    catch
        _:_ -> [{text, <<"[invalid media block]">>}]
    end.

truncate_binary(Bin, Max) when byte_size(Bin) > Max ->
    binary_part(Bin, 0, Max);
truncate_binary(Bin, _Max) ->
    Bin.

handle_cast(emit_initial, State) ->
    State1 = send_available_commands(State),
    State2 = send_pending_notices(State1),
    {noreply, State2};
handle_cast({command_done, RequestId}, State) ->
    case maps:get(active_prompt, State) of
        #{request_id := RequestId} ->
            State1 = State#{
                active_prompt := nil,
                tool_contexts := #{},
                streamed_text := false,
                streamed_thinking := false
            },
            _ = persist(State1),
            {noreply, State1};
        _ ->
            {noreply, State}
    end;
handle_cast(_Message, State) ->
    {noreply, State}.

handle_info({agent_event, Event}, State) ->
    {noreply, handle_agent_event(Event, State)};
handle_info({'EXIT', Pid, Reason}, State) ->
    case {Pid =:= maps:get(agent, State), Pid =:= maps:get(conn, State)} of
        {true, _} ->
            {stop, {agent_exited, Reason}, State};
        {false, true} ->
            {stop, {conn_exited, Reason}, State};
        {false, false} ->
            {noreply, State}
    end;
handle_info(_Message, State) ->
    {noreply, State}.

terminate(_Reason, State) ->
    _ = persist(State),
    fail_remaining_tools(State),
    baymax_mcp:stop_servers(maps:get(mcp_pids, State, [])),
    _ =
        try
            pi_agent:abort(maps:get(agent, State))
        catch
            _:_ -> ok
        end,
    _ =
        try
            gen_server:stop(maps:get(agent, State), shutdown, 1000)
        catch
            _:_ -> ok
        end,
    ok.

before_tool_call(SessionPid, #{call := Call, args := Args}, Signal) ->
    case pi_signal:aborted(Signal) of
        true ->
            block_operation(<<"Operation aborted">>);
        false ->
            case session_call(SessionPid, {prepare_tool_call, Call, Args}) of
                {ok, Info} ->
                    maybe_request_permission(Info, Call, Signal);
                _ ->
                    block_operation(<<"Session is not available">>)
            end
    end.

session_call(SessionPid, Request) ->
    try
        gen_server:call(SessionPid, Request, 5000)
    catch
        exit:_ -> {error, unavailable}
    end.

maybe_request_permission(Info, Call, Signal) ->
    Name = maps:get(name, Call),
    Mode = maps:get(mode, Info, <<"ask">>),
    case needs_permission(Name) of
        false ->
            #{};
        true when Mode =:= <<"code">> ->
            #{};
        true when Mode =:= <<"readonly">> ->
            block_operation(<<"Session is read-only">>);
        true ->
            case pi_signal:aborted(Signal) of
                true ->
                    block_operation(<<"Operation aborted">>);
                false ->
                    request_permission(Info, Signal)
            end
    end.

request_permission(Info, Signal) ->
    Conn = maps:get(conn, Info),
    SessionId = maps:get(session_id, Info),
    AcpId = maps:get(acp_id, Info),
    Fields = maps:get(fields, Info),
    ToolCall = Fields#{
        <<"toolCallId">> => AcpId,
        <<"status">> => <<"pending">>
    },
    Options = [
        #{
            <<"optionId">> => <<"allow_once">>,
            <<"name">> => <<"Allow once">>,
            <<"kind">> => <<"allow_once">>
        },
        #{
            <<"optionId">> => <<"reject_once">>,
            <<"name">> => <<"Reject">>,
            <<"kind">> => <<"reject_once">>
        }
    ],
    Params = #{
        <<"sessionId">> => SessionId,
        <<"toolCall">> => ToolCall,
        <<"options">> => Options
    },
    case
        acp:call_client(
            Conn,
            SessionId,
            <<"session/request_permission">>,
            Params,
            300000
        )
    of
        {ok, #{
            <<"outcome">> := #{
                <<"outcome">> := <<"selected">>,
                <<"optionId">> := <<"allow_once">>
            }
        }} ->
            case pi_signal:aborted(Signal) of
                true -> block_operation(<<"Operation aborted">>);
                false -> #{}
            end;
        {ok, #{
            <<"outcome">> := #{<<"outcome">> := <<"selected">>}
        }} ->
            block_operation(<<"Permission denied by user">>);
        {ok, #{<<"outcome">> := #{<<"outcome">> := <<"cancelled">>}}} ->
            block_operation(<<"Operation aborted">>);
        {ok, _} ->
            block_operation(<<"Permission denied">>);
        {error, cancelled} ->
            block_operation(<<"Operation aborted">>);
        {error, Error} ->
            block_operation(
                <<"Permission request failed: ",
                    (baymax_acp_tools:format_error(Error))/binary>>
            )
    end.

needs_permission(<<"write_file">>) -> true;
needs_permission(<<"bash">>) -> true;
needs_permission(_) -> false.

block_operation(Reason) ->
    #{
        block => true,
        block_reason => Reason,
        block_terminate => false
    }.

handle_agent_event({message_start, #{type := assistant}}, State) ->
    {MessageId, State1} = allocate_message_id(State),
    State1#{
        streamed_text := false,
        streamed_thinking := false,
        stream_message_id := MessageId
    };
handle_agent_event(
    {message_update, _Message, {text_delta, _Index, Delta, _Partial}},
    State
) when is_binary(Delta), Delta =/= <<>> ->
    MessageId = maps:get(stream_message_id, State, nil),
    send_update(
        State, acp_updates:agent_message_chunk(Delta, MessageId)
    ),
    State#{streamed_text := true};
handle_agent_event(
    {message_update, _Message, {thinking_delta, _Index, Delta, _Partial}},
    State
) when is_binary(Delta), Delta =/= <<>> ->
    MessageId = maps:get(stream_message_id, State, nil),
    send_update(
        State, acp_updates:agent_thought_chunk(Delta, MessageId)
    ),
    State#{streamed_thinking := true};
handle_agent_event(
    {message_end, #{type := assistant} = Message}, State
) ->
    handle_assistant_message_end(Message, State);
handle_agent_event(
    {tool_execution_start, CallId, Name, Args}, State
) ->
    Call = #{
        call_id => CallId,
        name => Name,
        arguments => Args,
        arguments_error => nil
    },
    {Ctx, State1} = ensure_tool_context(Call, Args, State),
    Update = acp_protocol:tool_call_update(
        maps:get(acp_id, Ctx), <<"in_progress">>
    ),
    send_update(State1, Update),
    State1;
handle_agent_event(
    {tool_execution_update, CallId, _Name, _Args, Result}, State
) ->
    case maps:find(CallId, maps:get(tool_contexts, State)) of
        {ok, Ctx} ->
            Content = baymax_acp_format:tool_result_content(Result),
            case Content of
                [] ->
                    State;
                _ ->
                    Update = acp_protocol:tool_call_update(
                        maps:get(acp_id, Ctx),
                        <<"in_progress">>,
                        #{<<"content">> => Content}
                    ),
                    send_update(State, Update),
                    State
            end;
        error ->
            State
    end;
handle_agent_event(
    {tool_execution_end, CallId, Name, Result, IsError, _Duration}, State
) ->
    Call = #{
        call_id => CallId,
        name => Name,
        arguments => #{},
        arguments_error => nil
    },
    {Ctx, State1} = ensure_tool_context(Call, #{}, State),
    Status = status_for_result(IsError),
    Content = baymax_acp_format:tool_result_content(Result),
    Update = acp_protocol:tool_call_update(
        maps:get(acp_id, Ctx),
        Status,
        #{<<"content">> => Content}
    ),
    send_update(State1, Update),
    Contexts = maps:remove(CallId, maps:get(tool_contexts, State1)),
    State1#{tool_contexts := Contexts};
handle_agent_event({agent_end, NewMessages}, State) ->
    handle_agent_end(NewMessages, State);
handle_agent_event(_Event, State) ->
    State.

handle_assistant_message_end(Message, State) ->
    Content = maps:get(content, Message, []),
    Text = join_parts(Content, text),
    Thinking = join_parts(Content, thinking),
    State0 =
        case
            {
                maps:get(streamed_text, State) orelse
                    maps:get(streamed_thinking, State) orelse
                    Text =:= <<>> andalso Thinking =:= <<>>,
                maps:get(stream_message_id, State, nil)
            }
        of
            {false, nil} ->
                {_Id, Acc} = allocate_message_id(State),
                Acc;
            _ ->
                State
        end,
    MessageId = maps:get(stream_message_id, State0, nil),
    State1 =
        case {maps:get(streamed_text, State0), Text} of
            {false, T} when T =/= <<>> ->
                send_update(
                    State0,
                    acp_updates:agent_message_chunk(T, MessageId)
                ),
                State0#{streamed_text := true};
            _ ->
                State0
        end,
    State2 =
        case {maps:get(streamed_thinking, State1), Thinking} of
            {false, Thought} when Thought =/= <<>> ->
                send_update(
                    State1,
                    acp_updates:agent_thought_chunk(Thought, MessageId)
                ),
                State1#{streamed_thinking := true};
            _ ->
                State1
        end,
    State3 = lists:foldl(
        fun
            ({tool_call, Call}, Acc) ->
                Args = maps:get(arguments, Call, #{}),
                {_Ctx, Acc1} = ensure_tool_context(Call, Args, Acc),
                Acc1;
            (_, Acc) ->
                Acc
        end,
        State2,
        Content
    ),
    Reason = maps:get(stop_reason, Message, stop),
    Error = maps:get(error_message, Message, nil),
    State3#{
        last_stop_reason := Reason,
        last_error := Error
    }.

join_parts(Content, text) ->
    iolist_to_binary([
        Text
     || {text, Text} <- Content,
        is_binary(Text)
    ]);
join_parts(Content, thinking) ->
    iolist_to_binary([
        Text
     || {thinking, Text, _} <- Content,
        is_binary(Text)
    ]).

handle_agent_end(NewMessages, State) ->
    case maps:get(active_prompt, State) of
        nil ->
            State;
        Prompt ->
            State1 = fail_remaining_tools(State),
            {StopReason, ErrorMessage} = last_assistant_info(
                NewMessages, State1
            ),
            RequestId = maps:get(request_id, Prompt),
            Cancelled =
                maps:get(cancelled, Prompt) orelse StopReason =:= aborted,
            Outcome = prompt_outcome(
                Cancelled, StopReason, ErrorMessage
            ),
            _ = persist(State1),
            emit_usage_update(NewMessages, State1),
            acp:prompt_done(
                maps:get(conn, State1),
                maps:get(session_id, State1),
                RequestId,
                Outcome
            ),
            State1#{
                active_prompt := nil,
                tool_contexts := #{},
                streamed_text := false,
                streamed_thinking := false,
                stream_message_id := nil,
                last_stop_reason := nil,
                last_error := nil
            }
    end.

last_assistant_info(NewMessages, State) ->
    case find_last_assistant(lists:reverse(NewMessages)) of
        {Reason, Error} ->
            {Reason, Error};
        nil ->
            {maps:get(last_stop_reason, State), maps:get(last_error, State)}
    end.

find_last_assistant([]) ->
    nil;
find_last_assistant([#{type := assistant} = Message | _Rest]) ->
    {
        maps:get(stop_reason, Message, stop),
        maps:get(error_message, Message, nil)
    };
find_last_assistant([_ | Rest]) ->
    find_last_assistant(Rest).

emit_usage_update(Messages, State) ->
    case last_usage(Messages) of
        nil ->
            State;
        Usage ->
            Used = maps:get(total_tokens, Usage, 0),
            case Used > 0 of
                true ->
                    CostUsd = maps:get(cost_usd, Usage, 0.0),
                    Update =
                        case CostUsd > 0.0 of
                            true ->
                                acp_updates:usage_update(
                                    Used,
                                    128000,
                                    #{
                                        <<"amount">> => CostUsd,
                                        <<"currency">> => <<"USD">>
                                    }
                                );
                            false ->
                                acp_updates:usage_update(Used, 128000)
                        end,
                    send_update(State, Update),
                    State;
                false ->
                    State
            end
    end.

last_usage([]) ->
    nil;
last_usage([#{type := assistant, usage := Usage} | Rest]) ->
    case maps:get(total_tokens, Usage, 0) of
        N when is_integer(N), N > 0 -> Usage;
        _ -> last_usage(Rest)
    end;
last_usage([_ | Rest]) ->
    last_usage(Rest).

prompt_outcome(true, _StopReason, _ErrorMessage) ->
    {ok, acp_protocol:prompt_result(cancelled)};
prompt_outcome(false, length, _ErrorMessage) ->
    {ok, acp_protocol:prompt_result(max_tokens)};
prompt_outcome(false, error, ErrorMessage) ->
    Message =
        case ErrorMessage of
            M when is_binary(M), M =/= <<>> -> M;
            _ -> <<"Model request failed">>
        end,
    case binary:match(Message, <<"Maximum number of turns">>) of
        nomatch ->
            {error, -32603, Message, nil};
        _ ->
            {ok, acp_protocol:prompt_result(max_turn_requests)}
    end;
prompt_outcome(false, _StopReason, _ErrorMessage) ->
    {ok, acp_protocol:prompt_result(end_turn)}.

persist(State) ->
    case maps:get(store_dir, State, false) of
        false ->
            ok;
        StoreDir ->
            case current_messages(maps:get(agent, State)) of
                {ok, Messages} ->
                    Result = baymax_session_store:save(
                        StoreDir,
                        maps:get(session_id, State),
                        #{
                            cwd => maps:get(cwd, State),
                            messages => Messages,
                            title => maps:get(title, State, nil),
                            mode => maps:get(mode, State, <<"ask">>)
                        }
                    ),
                    log_persist_result(Result);
                error ->
                    ok
            end
    end.

current_messages(Agent) ->
    try {ok, pi_agent:messages(Agent)} of
        Result -> Result
    catch
        _:_ -> error
    end.

log_persist_result(ok) ->
    ok;
log_persist_result({error, Reason}) ->
    io:format(
        standard_error,
        "baymax session persist failed: ~p~n",
        [Reason]
    ),
    ok.

count_tool_calls(Messages) ->
    lists:sum([count_message_tool_calls(Message) || Message <- Messages]).

count_message_tool_calls(#{content := Parts}) when is_list(Parts) ->
    length([1 || {tool_call, _} <- Parts]);
count_message_tool_calls(_Message) ->
    0.

fail_remaining_tools(State) ->
    Contexts = maps:get(tool_contexts, State),
    maps:foreach(
        fun(_CallId, Ctx) ->
            Update = acp_protocol:tool_call_update(
                maps:get(acp_id, Ctx),
                <<"failed">>,
                #{
                    <<"content">> => [
                        acp_protocol:content_block(
                            <<"Tool call did not complete">>
                        )
                    ]
                }
            ),
            send_update(State, Update)
        end,
        Contexts
    ),
    State#{tool_contexts := #{}}.

ensure_tool_context(Call, Args, State) ->
    CallId = maps:get(call_id, Call),
    Contexts = maps:get(tool_contexts, State),
    case maps:find(CallId, Contexts) of
        {ok, Ctx} ->
            {Ctx, State};
        error ->
            AcpId = <<
                "tool_",
                (integer_to_binary(maps:get(next_tool_id, State)))/binary
            >>,
            Name = maps:get(name, Call),
            Cwd = maps:get(cwd, State),
            Fields = baymax_acp_format:tool_call_fields(Name, Args, Cwd),
            Ctx = #{
                acp_id => AcpId,
                name => Name,
                args => Args,
                fields => Fields
            },
            State1 = State#{
                next_tool_id := maps:get(next_tool_id, State) + 1,
                tool_contexts := Contexts#{CallId => Ctx}
            },
            Update = acp_protocol:tool_call(AcpId, <<"pending">>, Fields),
            send_update(State1, Update),
            {Ctx, State1}
    end.

send_update(State, Update) ->
    acp:session_update(
        maps:get(conn, State),
        maps:get(session_id, State),
        Update
    ).

build_system_prompt(nil) ->
    baymax_tools:system_prompt();
build_system_prompt(#{mode := <<"override">>, content := Content}) ->
    Content;
build_system_prompt(#{mode := <<"append">>, content := Content}) ->
    Base = baymax_tools:system_prompt(),
    <<Base/binary, "\n\n", Content/binary>>;
build_system_prompt(_Other) ->
    baymax_tools:system_prompt().

initial_mode(Opts) ->
    case maps:get(mode, Opts, <<"ask">>) of
        Mode when is_binary(Mode) ->
            case valid_mode(Mode) of
                true -> Mode;
                false -> <<"ask">>
            end;
        _ ->
            <<"ask">>
    end.

status_for_result(true) -> <<"failed">>;
status_for_result(false) -> <<"completed">>.

format_error(Reason) when is_binary(Reason) ->
    Reason;
format_error(Reason) ->
    format_term(Reason).

format_reason(Class, Reason) ->
    unicode:characters_to_binary(
        io_lib:format("~p:~p", [Class, Reason])
    ).

format_term(Term) ->
    unicode:characters_to_binary(io_lib:format("~p", [Term])).
