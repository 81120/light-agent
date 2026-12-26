-module(baymax_subagent).

-export([create/2]).

-spec create(map(), map()) -> pi_tool:tool().

create(Bridge, Opts) ->
    pi_tool:build(
        <<"delegate_task">>,
        <<"Delegate a focused research or reading task to a child subagent. ",
            "The subagent can read files and search the web but cannot write files ",
            "or run commands. Returns the subagent's final findings.">>,
        pi_schema:obj(
            [
                {<<"task">>,
                    pi_schema:str([
                        {description, <<"Task instruction for the subagent">>}
                    ])},
                {<<"title">>,
                    pi_schema:str([
                        {description,
                            <<"Short display title for the subagent">>}
                    ])}
            ],
            [{required, [<<"task">>]}]
        ),
        fun(Context) ->
            execute(
                Bridge,
                Opts,
                maps:get(args, Context),
                maps:get(signal, Context)
            )
        end,
        [{label, <<"Delegate task">>}]
    ).

execute(Bridge, Opts, Args, Signal) ->
    Task = pi_tool_helpers:string_arg(Args, <<"task">>),
    Title = title_for(Args, Task),
    case Task of
        <<>> ->
            tool_error(<<"task is required">>);
        _ ->
            case pi_signal:aborted(Signal) of
                true ->
                    tool_error(<<"Operation aborted">>);
                false ->
                    delegate(Bridge, Opts, Task, Title, Signal)
            end
    end.

title_for(Args, Task) ->
    case maps:get(<<"title">>, Args, nil) of
        Title when is_binary(Title), Title =/= <<>> ->
            Title;
        _ ->
            truncate(Task, 60)
    end.

delegate(Bridge, Opts, Task, Title, Signal) ->
    Conn = maps:get(conn, Bridge),
    ParentId = maps:get(session_id, Bridge),
    ChildId = <<
        "child_", (integer_to_binary(erlang:unique_integer([positive])))/binary
    >>,
    MessageId = <<
        "msg_", (integer_to_binary(erlang:unique_integer([positive])))/binary
    >>,
    Ok = acp:register_child(Conn, ParentId, ChildId),
    case Ok of
        ok ->
            Announce = #{
                <<"title">> => Title,
                <<"description">> => truncate(Task, 200),
                <<"cwd">> => maps:get(cwd, Bridge),
                <<"capabilities">> => #{},
                <<"state">> => #{<<"state">> => <<"running">>}
            },
            _ = acp:session_update_sync(
                Conn,
                ParentId,
                acp_updates:subagent_update(ChildId, Announce)
            ),
            _ = acp:session_update_sync(
                Conn,
                ChildId,
                acp_updates:session_message(MessageId, #{
                    <<"senderSessionId">> => ParentId,
                    <<"recipientSessionId">> => ChildId,
                    <<"content">> => [acp_protocol:text_content(Task)]
                })
            ),
            Parent = self(),
            ChildPid = spawn_link(fun() ->
                run_child(Parent, Bridge, Opts, ChildId, Task)
            end),
            MonRef = erlang:monitor(process, ChildPid),
            Deadline = erlang:monotonic_time(millisecond) + 300000,
            wait_child(
                ChildPid,
                MonRef,
                Deadline,
                Bridge,
                ChildId,
                Signal,
                false
            );
        {error, Reason} ->
            tool_error(
                <<"Could not register subagent: ",
                    (baymax_acp_tools:format_error(Reason))/binary>>
            )
    end.

wait_child(ChildPid, MonRef, Deadline, Bridge, ChildId, Signal, Aborted) ->
    receive
        {subagent_done, ChildPid, Text, StopReason, ErrorMessage} ->
            erlang:demonitor(MonRef, [flush]),
            subagent_result(ChildId, Text, StopReason, ErrorMessage);
        {'DOWN', MonRef, process, ChildPid, Reason} ->
            tool_error(
                <<"Subagent terminated: ", (format_term(Reason))/binary>>
            )
    after 100 ->
        Now = erlang:monotonic_time(millisecond),
        case Now > Deadline of
            true ->
                ChildPid ! abort,
                erlang:demonitor(MonRef, [flush]),
                tool_error(<<"Subagent timed out">>);
            false ->
                Aborted1 =
                    case pi_signal:aborted(Signal) of
                        true when not Aborted ->
                            ChildPid ! abort,
                            true;
                        true ->
                            true;
                        false ->
                            Aborted
                    end,
                wait_child(
                    ChildPid,
                    MonRef,
                    Deadline,
                    Bridge,
                    ChildId,
                    Signal,
                    Aborted1
                )
        end
    end.

subagent_result(_ChildId, _Text, aborted, _Error) ->
    tool_error(<<"Subagent was cancelled">>);
subagent_result(_ChildId, _Text, cancelled, _Error) ->
    tool_error(<<"Subagent was cancelled">>);
subagent_result(_ChildId, _Text, error, ErrorMessage) ->
    tool_error(
        <<"Subagent failed: ",
            (default_binary(ErrorMessage, <<"unknown error">>))/binary>>
    );
subagent_result(ChildId, Text, _StopReason, _Error) ->
    ResultText =
        case Text of
            <<>> -> <<"(subagent returned no output)">>;
            _ -> Text
        end,
    pi_tool:text(ResultText, [
        {details, #{<<"subagent_session_id">> => ChildId}}
    ]).

run_child(Parent, Bridge, Opts, ChildId, Task) ->
    Conn = maps:get(conn, Bridge),
    ChildBridge = Bridge#{session_id => ChildId},
    Tools = baymax_acp_tools:build_child(ChildBridge),
    BasePrompt = maps:get(system_prompt, Opts),
    SystemPrompt = <<
        BasePrompt/binary,
        "\n\nYou are a delegated subagent. Focus only on the assigned task. ",
        "You may read files and search the web, but must not modify files or run ",
        "commands. Return concise, concrete findings for the parent agent."
    >>,
    AgentOpts = [
        {system_prompt, SystemPrompt},
        {model, maps:get(model, Opts)},
        {stream_fn, maps:get(stream_fn, Opts)},
        {tools, Tools},
        {max_turns, 30}
    ],
    case pi_agent:start_link(AgentOpts) of
        {ok, Agent} ->
            _ = pi_agent:subscribe(Agent, self()),
            _ = pi_agent:prompt(Agent, Task),
            RelayState = #{
                parent => Parent,
                bridge => ChildBridge,
                child_id => ChildId,
                conn => Conn,
                parent_id => maps:get(session_id, Bridge),
                agent => Agent,
                cwd => maps:get(cwd, Bridge),
                tool_ctx => #{},
                next_tool => 1,
                streamed_text => false,
                streamed_thinking => false,
                next_message_id => 1,
                stream_message_id => nil,
                last_stop => nil,
                last_error => nil
            },
            relay(RelayState);
        {error, Reason} ->
            notify_parent_idle(
                Conn,
                maps:get(session_id, Bridge),
                ChildId,
                error,
                format_term(Reason)
            ),
            Parent !
                {
                    subagent_done,
                    self(),
                    <<>>,
                    error,
                    format_term(Reason)
                }
    end.

relay(State) ->
    receive
        {agent_event, Event} ->
            relay(handle_event(Event, State));
        abort ->
            _ =
                try
                    pi_agent:abort(maps:get(agent, State))
                catch
                    _:_ -> ok
                end,
            relay(State)
    after 600000 ->
        _ = pi_agent:abort(maps:get(agent, State)),
        finish(State, <<>>, error, <<"Subagent timed out">>)
    end.

handle_event({message_start, #{type := assistant}}, State) ->
    {MessageId, State1} = allocate_message_id(State),
    State1#{
        streamed_text := false,
        streamed_thinking := false,
        stream_message_id := MessageId
    };
handle_event(
    {message_update, _Message, {text_delta, _Index, Delta, _Partial}}, State
) when is_binary(Delta), Delta =/= <<>> ->
    MessageId = maps:get(stream_message_id, State, nil),
    send_child_update(
        State, acp_updates:agent_message_chunk(Delta, MessageId)
    ),
    State#{streamed_text := true};
handle_event(
    {message_update, _Message, {thinking_delta, _Index, Delta, _Partial}},
    State
) when is_binary(Delta), Delta =/= <<>> ->
    MessageId = maps:get(stream_message_id, State, nil),
    send_child_update(
        State, acp_updates:agent_thought_chunk(Delta, MessageId)
    ),
    State#{streamed_thinking := true};
handle_event({message_end, #{type := assistant} = Message}, State) ->
    Content = maps:get(content, Message, []),
    MessageId = maps:get(stream_message_id, State, nil),
    State1 =
        case {maps:get(streamed_text, State), join_parts(Content, text)} of
            {false, Text} when Text =/= <<>> ->
                send_child_update(
                    State, acp_updates:agent_message_chunk(Text, MessageId)
                ),
                State#{streamed_text := true};
            _ ->
                State
        end,
    State2 =
        case
            {
                maps:get(streamed_thinking, State1),
                join_parts(
                    Content, thinking
                )
            }
        of
            {false, Thought} when Thought =/= <<>> ->
                send_child_update(
                    State1,
                    acp_updates:agent_thought_chunk(Thought, MessageId)
                ),
                State1#{streamed_thinking := true};
            _ ->
                State1
        end,
    State2#{
        last_stop := maps:get(stop_reason, Message, stop),
        last_error := maps:get(error_message, Message, nil)
    };
handle_event({tool_execution_start, CallId, Name, Args}, State) ->
    Fields = baymax_acp_format:tool_call_fields(
        Name, Args, maps:get(cwd, State)
    ),
    Id = <<
        "ctool_", (integer_to_binary(maps:get(next_tool, State)))/binary
    >>,
    send_child_update(State, acp_protocol:tool_call(Id, <<"pending">>, Fields)),
    send_child_update(
        State, acp_protocol:tool_call_update(Id, <<"in_progress">>)
    ),
    Ctx = maps:get(tool_ctx, State),
    State#{
        next_tool := maps:get(next_tool, State) + 1,
        tool_ctx := Ctx#{CallId => Id}
    };
handle_event(
    {tool_execution_end, CallId, _Name, Result, IsError, _Duration}, State
) ->
    Ctx = maps:get(tool_ctx, State),
    case maps:find(CallId, Ctx) of
        {ok, Id} ->
            Status =
                case IsError of
                    true -> <<"failed">>;
                    false -> <<"completed">>
                end,
            Content = baymax_acp_format:tool_result_content(Result),
            send_child_update(
                State,
                acp_protocol:tool_call_update(
                    Id, Status, #{<<"content">> => Content}
                )
            ),
            State#{tool_ctx := maps:remove(CallId, Ctx)};
        error ->
            State
    end;
handle_event({agent_end, NewMessages}, State) ->
    {Text, StopReason, Error} = final_info(NewMessages, State),
    finish(State, Text, StopReason, Error);
handle_event(_Event, State) ->
    State.

allocate_message_id(State) ->
    Next = maps:get(next_message_id, State, 1),
    Id = <<
        "msg_agent_", (integer_to_binary(Next))/binary
    >>,
    {Id, State#{next_message_id := Next + 1}}.

final_info(Messages, State) ->
    case find_last_assistant(lists:reverse(Messages)) of
        #{type := assistant} = Message ->
            {
                join_parts(maps:get(content, Message, []), text),
                maps:get(stop_reason, Message, stop),
                maps:get(error_message, Message, nil)
            };
        nil ->
            {
                <<>>,
                maps:get(last_stop, State, stop),
                maps:get(last_error, State, nil)
            }
    end.

find_last_assistant([]) ->
    nil;
find_last_assistant([#{type := assistant} = Message | _Rest]) ->
    Message;
find_last_assistant([_ | Rest]) ->
    find_last_assistant(Rest).

finish(State, Text, StopReason, ErrorMessage) ->
    Conn = maps:get(conn, State),
    ParentId = maps:get(parent_id, State),
    ChildId = maps:get(child_id, State),
    notify_parent_idle(
        Conn, ParentId, ChildId, StopReason, ErrorMessage
    ),
    Agent = maps:get(agent, State),
    unlink(Agent),
    _ =
        try
            gen_server:stop(Agent, shutdown, 1000)
        catch
            _:_ -> ok
        end,
    maps:get(parent, State) !
        {
            subagent_done,
            self(),
            Text,
            StopReason,
            ErrorMessage
        },
    ok.

notify_parent_idle(Conn, ParentId, ChildId, StopReason, ErrorMessage) ->
    StopBin = stop_reason_binary(StopReason),
    State0 = #{
        <<"state">> => <<"idle">>,
        <<"stopReason">> => StopBin
    },
    State =
        case {StopBin, ErrorMessage} of
            {<<"error">>, Msg} when is_binary(Msg), Msg =/= <<>> ->
                State0#{
                    <<"error">> => #{
                        <<"code">> => -32603,
                        <<"message">> => Msg
                    }
                };
            _ ->
                State0
        end,
    _ = acp:session_update_sync(
        Conn,
        ParentId,
        acp_updates:subagent_update(ChildId, #{<<"state">> => State})
    ),
    ok.

stop_reason_binary(aborted) -> <<"cancelled">>;
stop_reason_binary(cancelled) -> <<"cancelled">>;
stop_reason_binary(error) -> <<"error">>;
stop_reason_binary(length) -> <<"max_tokens">>;
stop_reason_binary(max_turn_requests) -> <<"max_turn_requests">>;
stop_reason_binary(_) -> <<"end_turn">>.

send_child_update(State, Update) ->
    acp:session_update(
        maps:get(conn, State),
        maps:get(child_id, State),
        Update
    ).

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

default_binary(Value, _Default) when is_binary(Value), Value =/= <<>> ->
    Value;
default_binary(_Value, Default) ->
    Default.

truncate(Bin, Max) when byte_size(Bin) > Max ->
    binary_part(Bin, 0, Max);
truncate(Bin, _Max) ->
    Bin.

format_term(Term) ->
    unicode:characters_to_binary(io_lib:format("~p", [Term])).

tool_error(Message) ->
    pi_tool:text(Message, [{is_error, true}]).
