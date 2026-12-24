-module(pi_loop).

-export([run/6, partial/1]).

-export_type([loop_event/0]).

-type loop_event() :: term().

-spec run(
    map(),
    pid(),
    pi_llm_context:context(),
    pi_signal:signal(),
    fun((loop_event()) -> any()),
    [pi_message:message()]
) ->
    [pi_message:message()].
-spec partial(term()) -> map() | nil.

partial({assistant_start, Message}) when is_map(Message) -> Message;
partial({text_start, _Index, Partial}) when is_map(Partial) -> Partial;
partial({text_delta, _Index, _Delta, Partial}) when is_map(Partial) -> Partial;
partial({text_end, _Index, _Content, Partial}) when is_map(Partial) ->
    Partial;
partial({thinking_start, _Index, Partial}) when is_map(Partial) -> Partial;
partial({thinking_delta, _Index, _Delta, Partial}) when is_map(Partial) ->
    Partial;
partial({thinking_end, _Index, _Content, Partial}) when is_map(Partial) ->
    Partial;
partial({toolcall_start, _Index, Partial}) when is_map(Partial) -> Partial;
partial({toolcall_delta, _Index, _Delta, Partial}) when is_map(Partial) ->
    Partial;
partial({toolcall_end, _Index, _ToolCall, Partial}) when is_map(Partial) ->
    Partial;
partial(_Event) ->
    nil.

run(Config, Agent, Context, Signal, Emit, Prompts) ->
    State0 =
        #{
            config => Config,
            agent => Agent,
            context => lists:reverse(maps:get(messages, Context)),
            new_messages => [],
            tools => maps:get(tools, Context),
            signal => Signal,
            emit => Emit,
            pending => drain(maps:get(drain_steering, Config, nil)),
            explicit_continuation => false,
            turns => 0,
            stop => false,
            first => true,
            has_more => false
        },
    Emit(agent_start),
    Emit(turn_start),
    State1 = emit_all(State0, Prompts),
    State2 = turn_loop(State1),
    Result = lists:reverse(maps:get(new_messages, State2)),
    Emit({agent_end, Result}),
    Result.

turn_loop(#{stop := true} = State) ->
    State;
turn_loop(State) ->
    State1 = while_loop(State#{has_more := false}),
    case maps:get(stop, State1) of
        true ->
            State1;
        false ->
            FollowUps = drain(
                maps:get(drain_follow_up, maps:get(config, State1), nil)
            ),
            Explicit = maps:get(explicit_continuation, State1),
            case true of
                _ when FollowUps =/= [] ->
                    turn_loop(State1#{
                        explicit_continuation := false, pending := FollowUps
                    });
                _ ->
                    case Explicit of
                        true ->
                            turn_loop(State1#{explicit_continuation := false});
                        false ->
                            State1
                    end
            end
    end.

while_loop(#{stop := true} = State) ->
    State;
while_loop(#{first := false, has_more := false, pending := []} = State) ->
    State;
while_loop(State) ->
    while_loop(loop_body(State)).

loop_body(State) ->
    First = maps:get(first, State),
    State1 = State#{first := false},
    Emit = maps:get(emit, State1),
    case First of
        true -> ok;
        false -> Emit(turn_start)
    end,
    Config = maps:get(config, State1),
    MaxTurns = maps:get(max_turns, Config),
    case maps:get(turns, State1) >= MaxTurns of
        true ->
            Message =
                error_assistant(
                    maps:get(model, Config),
                    error,
                    <<"Maximum number of turns (",
                        (integer_to_binary(MaxTurns))/binary, ") exceeded">>
                ),
            State2 = append(State1, Message),
            State3 = emit_message(State2, Message),
            Emit({turn_end, Message, []}),
            State3#{stop := true};
        false ->
            State2 = State1#{turns := maps:get(turns, State1) + 1},
            Queued = lists:reverse(maps:get(pending, State2)),
            State3 = State2#{pending := []},
            State4 = emit_all(State3, Queued),
            {State5, Assistant} = stream_assistant(State4),
            State6 = State5#{
                new_messages := [Assistant | maps:get(new_messages, State5)]
            },
            StopReason = maps:get(stop_reason, Assistant),
            case lists:member(StopReason, [error, aborted]) of
                true ->
                    Turn =
                        turn_context(
                            Assistant,
                            [],
                            current_context(State6),
                            lists:reverse(maps:get(new_messages, State6))
                        ),
                    finish_turn(State6, Turn),
                    Emit({turn_end, Assistant, []}),
                    State6#{stop := true};
                false ->
                    ToolCalls = pi_message:tool_calls(
                        maps:get(content, Assistant)
                    ),
                    Outcomes =
                        case true of
                            _ when ToolCalls =:= [] ->
                                [];
                            _ when StopReason =:= length ->
                                pi_tool_runner:fail_truncated(Emit, ToolCalls);
                            _ ->
                                pi_tool_runner:execute(
                                    Config,
                                    Assistant,
                                    current_context(State6),
                                    maps:get(signal, State6),
                                    Emit,
                                    ToolCalls
                                )
                        end,
                    BatchTerminate =
                        Outcomes =/= [] andalso
                            lists:all(
                                fun(O) ->
                                    maps:get(terminate, maps:get(result, O))
                                end,
                                Outcomes
                            ),
                    ToolResults = [result_message(O) || O <- Outcomes],
                    State7 = emit_all(State6, ToolResults),
                    Turn =
                        turn_context(
                            Assistant,
                            ToolResults,
                            current_context(State7),
                            lists:reverse(maps:get(new_messages, State7))
                        ),
                    Decision = finish_turn(State7, Turn),
                    Emit({turn_end, Assistant, ToolResults}),
                    case Decision of
                        'end' ->
                            State7#{stop := true};
                        _Other ->
                            ExplicitContinuation = Decision =:= continue,
                            Pending = drain(
                                maps:get(
                                    drain_steering,
                                    maps:get(config, State7),
                                    nil
                                )
                            ),
                            HasMore =
                                not BatchTerminate andalso Outcomes =/= [],
                            ExplicitContinuation2 =
                                case HasMore orelse Pending =/= [] of
                                    true -> false;
                                    false -> ExplicitContinuation
                                end,
                            State7#{
                                explicit_continuation := ExplicitContinuation2,
                                pending := Pending,
                                has_more := HasMore
                            }
                    end
            end
    end.

stream_assistant(State) ->
    Config = maps:get(config, State),
    Signal = maps:get(signal, State),
    Emit = maps:get(emit, State),
    case pi_signal:aborted(Signal) of
        true ->
            Message = error_assistant(
                maps:get(model, Config), aborted, <<"Operation aborted">>
            ),
            State1 = State#{context := [Message | maps:get(context, State)]},
            Emit({message_start, Message}),
            Emit({message_end, Message}),
            {State1, Message};
        false ->
            Transcript0 = lists:reverse(maps:get(context, State)),
            Transcript =
                case maps:get(transform_context, Config, nil) of
                    nil -> Transcript0;
                    Transform -> Transform(Transcript0, Signal)
                end,
            ConvertToLlm = maps:get(convert_to_llm, Config),
            LlmMessages = ConvertToLlm(Transcript),
            LoopPid = self(),
            OnEvent =
                fun(Event) ->
                    erlang:send(maps:get(agent, State), {stream_event, Event}),
                    erlang:send(LoopPid, {stream_event, Event})
                end,
            LlmContext = llm_context(LlmMessages, maps:get(tools, State)),
            StreamFn = maps:get(stream_fn, Config),
            Final =
                try
                    StreamFn(
                        maps:get(model, Config),
                        LlmContext,
                        maps:get(stream_options, Config),
                        OnEvent
                    )
                catch
                    error:Reason ->
                        Reason2 =
                            case pi_signal:aborted(Signal) of
                                true -> aborted;
                                false -> error
                            end,
                        error_assistant(
                            maps:get(model, Config),
                            Reason2,
                            exception_message(Reason)
                        )
                end,
            State1 = State#{context := [Final | maps:get(context, State)]},
            case partial_emitted() of
                true -> ok;
                false -> Emit({message_start, Final})
            end,
            Emit({message_end, Final}),
            {State1, Final}
    end.

partial_emitted() ->
    partial_emitted(false).

partial_emitted(Seen) ->
    receive
        {stream_event, Event} ->
            partial_emitted(Seen orelse partial(Event) =/= nil)
    after 0 ->
        Seen
    end.

finish_turn(State, Turn) ->
    Config = maps:get(config, State),
    case maps:get(finish_turn, Config, nil) of
        nil -> nil;
        Finish -> Finish(Turn, maps:get(signal, State))
    end.

current_context(State) ->
    llm_context(
        lists:reverse(maps:get(context, State)), maps:get(tools, State)
    ).

emit_all(State, Messages) ->
    lists:foldl(
        fun(Message, S) ->
            emit_message(append(S, Message), Message)
        end,
        State,
        Messages
    ).

emit_message(State, Message) ->
    Emit = maps:get(emit, State),
    Emit({message_start, Message}),
    Emit({message_end, Message}),
    State.

append(State, Message) ->
    State#{
        context := [Message | maps:get(context, State)],
        new_messages := [Message | maps:get(new_messages, State)]
    }.

drain(nil) -> [];
drain(Fun) -> Fun().

result_message(Outcome) ->
    Call = maps:get(call, Outcome),
    Result = maps:get(result, Outcome),
    #{
        type => tool_result,
        tool_call_id => maps:get(call_id, Call),
        tool_name => maps:get(name, Call),
        content => maps:get(parts, Result),
        details => maps:get(details, Result),
        is_error => maps:get(is_error, Outcome),
        timestamp => pi_message:now(),
        duration_ms => maps:get(duration_ms, Outcome)
    }.

error_assistant(Model, Reason, Message) ->
    #{
        type => assistant,
        content => [],
        api => maps:get(api, Model),
        provider => maps:get(provider, Model),
        model => maps:get(model_id, Model),
        usage => pi_usage:empty(),
        stop_reason => Reason,
        error_message => Message,
        timestamp => pi_message:now()
    }.

turn_context(Message, ToolResults, Context, NewMessages) ->
    #{
        message => Message,
        tool_results => ToolResults,
        context => Context,
        new_messages => NewMessages
    }.

llm_context(Messages, Tools) ->
    pi_llm_context:new(Messages, Tools).

exception_message(#{message := M}) when is_binary(M) ->
    M;
exception_message(Reason) ->
    format_term(Reason).

format_term(Term) ->
    unicode:characters_to_binary(io_lib:format("~p", [Term])).
