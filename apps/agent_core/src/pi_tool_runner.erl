-module(pi_tool_runner).

-export([execute/6, fail_truncated/2]).

-export_type([outcome/0]).

-type outcome() :: #{
    call := pi_message:tool_call(),
    result := pi_tool:result(),
    is_error := boolean(),
    duration_ms := non_neg_integer() | nil
}.

-spec execute(
    map(),
    pi_message:message(),
    pi_llm_context:context(),
    pi_signal:signal(),
    fun((term()) -> any()),
    [pi_message:tool_call()]
) -> [outcome()].
-spec fail_truncated(fun((term()) -> any()), [pi_message:tool_call()]) ->
    [outcome()].

execute(Config, Assistant, Context, Signal, Emit, ToolCalls) ->
    Prepared = [
        prepare(Config, Assistant, Context, Signal, Call)
     || Call <- ToolCalls
    ],
    ForceSequential =
        lists:any(
            fun
                (#{tool := Tool}) ->
                    Tool =/= nil andalso
                        maps:get(execution_mode, Tool) =:= sequential;
                (_) ->
                    false
            end,
            Prepared
        ),
    case
        maps:get(tool_execution, Config, parallel) =:= sequential orelse
            ForceSequential
    of
        true -> sequential(Config, Assistant, Context, Signal, Emit, Prepared);
        false -> parallel(Config, Assistant, Context, Signal, Emit, Prepared)
    end.

fail_truncated(Emit, ToolCalls) ->
    [fail_truncated_outcome(Emit, Call) || Call <- ToolCalls].

sequential(Config, Assistant, Context, Signal, Emit, Prepared) ->
    [
        run_sequential(Config, Assistant, Context, Signal, Emit, Item)
     || Item <- Prepared
    ].

parallel(Config, Assistant, Context, Signal, Emit, Prepared) ->
    Parent = self(),
    lists:foreach(
        fun(Item) ->
            Call = maps:get(call, Item),
            Emit(
                {tool_execution_start, maps:get(call_id, Call),
                    maps:get(name, Call), maps:get(arguments, Call)}
            )
        end,
        Prepared
    ),
    {Watched, _} =
        lists:foldl(
            fun(Item, {Acc, Index}) ->
                {ok, Pid} = pi_core_sup:start_task(fun() ->
                    Outcome =
                        run(
                            Config,
                            Assistant,
                            Context,
                            Signal,
                            fun(Event) ->
                                erlang:send(Parent, {tool_event, Event})
                            end,
                            Item
                        ),
                    erlang:send(Parent, {tool_done, Index, Outcome})
                end),
                {
                    [
                        #{
                            index => Index,
                            call => maps:get(call, Item),
                            monitor => erlang:monitor(process, Pid)
                        }
                        | Acc
                    ],
                    Index + 1
                }
            end,
            {[], 0},
            Prepared
        ),
    WatchedList = lists:reverse(Watched),
    Outcomes = collect(WatchedList, #{}, Emit),
    [maps:get(N, Outcomes) || N <- lists:seq(0, length(Prepared) - 1)].

collect([], Outcomes, _Emit) ->
    Outcomes;
collect(Watched, Outcomes, Emit) ->
    receive
        {tool_event, Event} ->
            Emit(Event),
            collect(Watched, Outcomes, Emit);
        {tool_done, Index, Outcome} ->
            Entry = find_by(
                fun(E) -> maps:get(index, E) =:= Index end, Watched
            ),
            erlang:demonitor(maps:get(monitor, Entry), [flush]),
            emit_end(Emit, Outcome),
            collect(
                lists:delete(Entry, Watched), Outcomes#{Index => Outcome}, Emit
            );
        {'DOWN', Ref, process, _Pid, Reason} ->
            Entry = find_by(
                fun(E) -> maps:get(monitor, E) =:= Ref end, Watched
            ),
            Outcome = crashed_outcome(Entry, Reason),
            emit_end(Emit, Outcome),
            Index = maps:get(index, Entry),
            collect(
                lists:delete(Entry, Watched), Outcomes#{Index => Outcome}, Emit
            )
    after infinity ->
        Outcomes
    end.

crashed_outcome(Entry, Reason) ->
    Result =
        pi_tool:text(
            <<"Tool execution crashed: ", (format_exit(Reason))/binary>>,
            [{is_error, true}]
        ),
    #{
        call => maps:get(call, Entry),
        result => Result,
        is_error => true,
        duration_ms => nil
    }.

prepare(Config, Assistant, Context, Signal, Call) ->
    case maps:get(arguments_error, Call) of
        nil ->
            Tools = maps:get(tools, Context),
            Name = maps:get(name, Call),
            case find_tool(Name, Tools) of
                nil ->
                    prep_error(
                        Call,
                        <<"Tool ", (inspect_bin(Name))/binary, " not found">>
                    );
                Tool ->
                    case
                        pi_json_schema:validate_arguments(
                            Tool, maps:get(arguments, Call)
                        )
                    of
                        {error, Message} ->
                            prep_error(Call, Message);
                        ok ->
                            prepare_with_hook(
                                Config, Assistant, Context, Signal, Call, Tool
                            )
                    end
            end;
        ArgumentsError ->
            prep_error(
                Call, <<"Invalid tool call arguments: ", ArgumentsError/binary>>
            )
    end.

prepare_with_hook(Config, Assistant, Context, Signal, Call, Tool) ->
    case maps:get(before_tool_call, Config, nil) of
        nil ->
            ready(Call, Tool);
        Hook ->
            HookResult =
                Hook(
                    #{
                        assistant => Assistant,
                        call => Call,
                        args => maps:get(arguments, Call),
                        context => Context
                    },
                    Signal
                ),
            case pi_signal:aborted(Signal) of
                true ->
                    prep_error(Call, <<"Operation aborted">>);
                false ->
                    case
                        is_map(HookResult) andalso
                            maps:get(block, HookResult, false)
                    of
                        true ->
                            Reason =
                                case maps:get(block_reason, HookResult, nil) of
                                    nil -> <<"Tool execution was blocked">>;
                                    R -> R
                                end,
                            #{
                                call => Call,
                                tool => Tool,
                                error => Reason,
                                blocked => true,
                                terminate => maps:get(
                                    block_terminate, HookResult, false
                                )
                            };
                        false ->
                            ready(Call, Tool)
                    end
            end
    end.

ready(Call, Tool) ->
    #{
        call => Call,
        tool => Tool,
        error => nil,
        blocked => false,
        terminate => false
    }.

prep_error(Call, Message) ->
    #{
        call => Call,
        tool => nil,
        error => Message,
        blocked => false,
        terminate => false
    }.

run(Config, Assistant, Context, Signal, Emit, Prepared) ->
    Call = maps:get(call, Prepared),
    Error = maps:get(error, Prepared),
    Blocked = maps:get(blocked, Prepared),
    Tool = maps:get(tool, Prepared),
    case true of
        _ when Error =/= nil orelse Blocked ->
            Result =
                pi_tool:text(
                    blocked_reason(Prepared),
                    [
                        {is_error, true},
                        {terminate, maps:get(terminate, Prepared)}
                    ]
                ),
            outcome(Call, Result, nil);
        _ ->
            case pi_signal:aborted(Signal) of
                true ->
                    outcome(
                        Call,
                        pi_tool:text(<<"Operation aborted">>, [{is_error, true}]),
                        nil
                    );
                false when Tool =:= nil ->
                    outcome(
                        Call,
                        pi_tool:text(blocked_reason(Prepared), [
                            {is_error, true}
                        ]),
                        nil
                    );
                false ->
                    CallId = maps:get(call_id, Call),
                    Name = maps:get(name, Call),
                    Arguments = maps:get(arguments, Call),
                    OnUpdate =
                        fun(Result) ->
                            Emit(
                                {tool_execution_update, CallId, Name, Arguments,
                                    Result}
                            )
                        end,
                    Started = erlang:monotonic_time(millisecond),
                    Executed =
                        try
                            Execute = maps:get(execute, Tool),
                            Execute(#{
                                tool_call_id => CallId,
                                args => Arguments,
                                signal => Signal,
                                on_update => OnUpdate
                            })
                        catch
                            error:Reason ->
                                pi_tool:text(
                                    error_message(Reason),
                                    [{is_error, true}]
                                );
                            Class:Reason ->
                                pi_tool:text(
                                    format_reason(Class, Reason),
                                    [{is_error, true}]
                                )
                        end,
                    DurationMs = erlang:monotonic_time(millisecond) - Started,
                    Updated =
                        apply_after_tool_call(
                            Config,
                            Assistant,
                            Context,
                            Signal,
                            Call,
                            Executed,
                            maps:get(is_error, Executed)
                        ),
                    outcome(Call, Updated, DurationMs)
            end
    end.

apply_after_tool_call(
    Config, Assistant, Context, Signal, Call, Result, IsError
) ->
    case maps:get(after_tool_call, Config, nil) of
        nil ->
            Result;
        Hook ->
            Update =
                Hook(
                    #{
                        assistant => Assistant,
                        call => Call,
                        args => maps:get(arguments, Call),
                        result => Result,
                        is_error => IsError,
                        context => Context
                    },
                    Signal
                ),
            apply_update(Update, Result)
    end.

apply_update(nil, Result) ->
    Result;
apply_update(Update, Result) when is_map(Update) ->
    Parts =
        case maps:get(content, Update, nil) of
            nil -> maps:get(parts, Result);
            P -> P
        end,
    Structured =
        case
            {
                maps:get(structured_content, Update, nil),
                maps:get(content, Update, nil)
            }
        of
            {Value, _} when Value =/= nil -> Value;
            {nil, P2} when P2 =/= nil -> nil;
            {nil, nil} -> maps:get(structured_content, Result)
        end,
    tool_result(
        Parts,
        case maps:get(details, Update, nil) of
            nil -> maps:get(details, Result);
            D -> D
        end,
        Structured,
        case maps:get(is_error, Update, nil) of
            nil -> maps:get(is_error, Result);
            V -> V
        end,
        case maps:get(terminate, Update, nil) of
            nil -> maps:get(terminate, Result);
            V -> V
        end
    ).

tool_result(Parts, Details, Structured, IsError, Terminate) ->
    #{
        parts => Parts,
        details => Details,
        structured_content => Structured,
        is_error => IsError,
        terminate => Terminate
    }.

blocked_reason(Prepared) ->
    case maps:get(error, Prepared) of
        nil ->
            case maps:get(blocked, Prepared) of
                true -> <<"Tool execution was blocked">>;
                false -> <<"Tool execution failed">>
            end;
        Error ->
            Error
    end.

outcome(Call, Result, DurationMs) ->
    #{
        call => Call,
        result => Result,
        is_error => maps:get(is_error, Result),
        duration_ms => DurationMs
    }.

emit_end(Emit, Outcome) ->
    Call = maps:get(call, Outcome),
    Emit(
        {tool_execution_end, maps:get(call_id, Call), maps:get(name, Call),
            maps:get(result, Outcome), maps:get(is_error, Outcome),
            maps:get(duration_ms, Outcome)}
    ).

find_tool(_Name, []) ->
    nil;
find_tool(Name, [Tool | Rest]) ->
    case maps:get(name, Tool) =:= Name of
        true -> Tool;
        false -> find_tool(Name, Rest)
    end.

find_by(_Pred, []) ->
    nil;
find_by(Pred, [H | T]) ->
    case Pred(H) of
        true -> H;
        false -> find_by(Pred, T)
    end.

inspect_bin(Bin) ->
    <<"\"", Bin/binary, "\"">>.

error_message(#{message := M}) when is_binary(M) ->
    M;
error_message(Reason) ->
    format_reason(error, Reason).

format_reason(Class, Reason) ->
    unicode:characters_to_binary(io_lib:format("~p:~p", [Class, Reason])).

format_exit(Reason) ->
    unicode:characters_to_binary(io_lib:format("~p", [Reason])).

fail_truncated_outcome(Emit, Call) ->
    CallId = maps:get(call_id, Call),
    Name = maps:get(name, Call),
    Emit({tool_execution_start, CallId, Name, maps:get(arguments, Call)}),
    Result =
        pi_tool:text(
            <<"Tool call ", (inspect_bin(Name))/binary,
                " was not executed: the response hit the output token limit, so its ",
                "arguments may be truncated. Re-issue the tool call with complete arguments.">>,
            [{is_error, true}]
        ),
    Emit({tool_execution_end, CallId, Name, Result, true, nil}),
    #{call => Call, result => Result, is_error => true, duration_ms => nil}.

run_sequential(Config, Assistant, Context, Signal, Emit, Item) ->
    Call = maps:get(call, Item),
    Emit(
        {tool_execution_start, maps:get(call_id, Call), maps:get(name, Call),
            maps:get(arguments, Call)}
    ),
    Outcome = run(Config, Assistant, Context, Signal, Emit, Item),
    emit_end(Emit, Outcome),
    Outcome.
