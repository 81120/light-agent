-module(pi_agent_tests).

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

scripted(Steps) ->
    {ok, _} = application:ensure_all_started(agent_core),
    {ok, StreamFn} = pi_scripted:start_link(Steps),
    StreamFn.

start_agent(Opts) ->
    {ok, Agent} = pi_agent:start_link(Opts),
    Agent.

collect_events(Agent, Fun) ->
    _Unsubscribe = pi_agent:subscribe(Agent, self()),
    Fun(),
    drain_events().

drain_events() ->
    receive
        {agent_event, Event} -> [Event | drain_events()]
    after 0 -> []
    end.

last_assistant(Agent) ->
    Messages = lists:reverse(pi_agent:messages(Agent)),
    find_first(
        fun(M) -> maps:get(type, M, undefined) =:= assistant end, Messages
    ).

find_first(_Pred, []) ->
    nil;
find_first(Pred, [H | T]) ->
    case Pred(H) of
        true -> H;
        false -> find_first(Pred, T)
    end.

tool_results(Agent) ->
    [
        M
     || M <- pi_agent:messages(Agent),
        maps:get(type, M, undefined) =:= tool_result
    ].

event_names(Events) ->
    [event_name(E) || E <- Events].

event_name(agent_start) -> agent_start;
event_name({agent_end, _}) -> agent_end;
event_name(turn_start) -> turn_start;
event_name({turn_end, _, _}) -> turn_end;
event_name({message_start, _}) -> message_start;
event_name({message_update, _, _}) -> message_update;
event_name({message_end, _}) -> message_end;
event_name({tool_execution_start, _, _, _}) -> tool_execution_start;
event_name({tool_execution_update, _, _, _, _}) -> tool_execution_update;
event_name({tool_execution_end, _, _, _, _, _}) -> tool_execution_end.

has_event(Name, Events) -> lists:member(Name, event_names(Events)).

echo_tool() ->
    pi_tool:build(
        <<"echo">>,
        <<"Echo the provided text back">>,
        pi_schema:obj(
            [{<<"text">>, pi_schema:str([{description, <<"Text to echo">>}])}],
            [{required, [<<"text">>]}]
        ),
        fun(Context) ->
            Args = maps:get(args, Context),
            Text =
                case maps:get(<<"text">>, Args, undefined) of
                    T when is_binary(T) -> T;
                    _ -> <<"missing">>
                end,
            pi_tool:text(Text)
        end
    ).

flush_log() ->
    receive
        {N, Entry} when is_integer(N), is_binary(Entry) ->
            [{N, Entry} | flush_log()]
    after 0 -> []
    end.

spin_until(Counter, Target) ->
    case atomics:get(Counter, 1) < Target of
        true ->
            timer:sleep(1),
            spin_until(Counter, Target);
        false ->
            ok
    end.

text_response_test() ->
    Agent = start_agent([
        {system_prompt, <<"You are helpful.">>},
        {model, model()},
        {stream_fn, scripted([{say, <<"Hello, world!">>}])}
    ]),
    Events = collect_events(Agent, fun() ->
        pi_agent:prompt_sync(Agent, <<"Hi">>)
    end),
    ?assert(has_event(agent_start, Events)),
    ?assert(has_event(agent_end, Events)),
    ?assert(has_event(turn_start, Events)),
    ?assert(has_event(turn_end, Events)),
    ?assert(has_event(message_update, Events)),
    ?assertEqual(3, length(pi_agent:messages(Agent))),
    Assistant = last_assistant(Agent),
    ?assertEqual(<<"Hello, world!">>, pi_message:text(Assistant)),
    ?assertEqual(stop, maps:get(stop_reason, Assistant)),
    ?assertNot(pi_agent:streaming(Agent)).

tool_call_flow_test() ->
    Agent = start_agent([
        {model, model()},
        {tools, [echo_tool()]},
        {stream_fn,
            scripted([
                {call_tools, [{<<"echo">>, #{<<"text">> => <<"hi">>}}]},
                {say, <<"Tool said hi">>}
            ])}
    ]),
    Events = collect_events(Agent, fun() ->
        pi_agent:prompt_sync(Agent, <<"Echo hi">>)
    end),
    ?assert(has_event(tool_execution_start, Events)),
    ?assert(has_event(tool_execution_end, Events)),
    ?assertEqual(4, length(pi_agent:messages(Agent))),
    Result = hd(tool_results(Agent)),
    ?assertNot(maps:get(is_error, Result)),
    ?assertEqual(<<"hi">>, pi_message:text(Result)),
    ?assertEqual(stop, maps:get(stop_reason, last_assistant(Agent))).

unknown_tool_test() ->
    Agent = start_agent([
        {model, model()},
        {stream_fn,
            scripted([
                {call_tools, [{<<"does_not_exist">>, #{}}]},
                {say, <<"recovered">>}
            ])}
    ]),
    pi_agent:prompt_sync(Agent, <<"Use a tool">>),
    Result = hd(tool_results(Agent)),
    ?assert(maps:get(is_error, Result)),
    ?assertNotEqual(
        nomatch, binary:match(pi_message:text(Result), <<"not found">>)
    ).

schema_validation_test() ->
    Agent = start_agent([
        {model, model()},
        {tools, [echo_tool()]},
        {stream_fn,
            scripted([
                {call_tools, [{<<"echo">>, #{}}]},
                {say, <<"fixed">>}
            ])}
    ]),
    pi_agent:prompt_sync(Agent, <<"Echo nothing">>),
    Result = hd(tool_results(Agent)),
    ?assert(maps:get(is_error, Result)),
    ?assertNotEqual(
        nomatch,
        binary:match(pi_message:text(Result), <<"missing required property">>)
    ).

before_hook_block_test() ->
    Executed = atomics:new(1, []),
    Dangerous = pi_tool:build(
        <<"dangerous">>,
        <<"Must not run">>,
        pi_schema:obj([]),
        fun(_Context) ->
            atomics:put(Executed, 1, 1),
            pi_tool:text(<<"ran">>)
        end
    ),
    Before = fun(_Context, _Signal) ->
        #{
            block => true,
            block_reason => <<"blocked by policy">>,
            block_terminate => false
        }
    end,
    Agent = start_agent([
        {model, model()},
        {tools, [Dangerous]},
        {before_tool_call, Before},
        {stream_fn,
            scripted([
                {call_tools, [{<<"dangerous">>, #{}}]},
                {say, <<"ok">>}
            ])}
    ]),
    pi_agent:prompt_sync(Agent, <<"Do not run it">>),
    ?assertNotEqual(1, atomics:get(Executed, 1)),
    Result = hd(tool_results(Agent)),
    ?assert(maps:get(is_error, Result)),
    ?assertEqual(<<"blocked by policy">>, pi_message:text(Result)).

parallel_tools_test() ->
    Parent = self(),
    Seq = atomics:new(1, []),
    Starts = atomics:new(1, []),
    Parallel = pi_tool:build(
        <<"concurrent">>,
        <<"Test concurrency">>,
        pi_schema:obj([]),
        fun(_Context) ->
            N1 = atomics:add_get(Seq, 1, 1),
            Parent ! {N1, <<"start">>},
            _ = atomics:add_get(Starts, 1, 1),
            spin_until(Starts, 2),
            N2 = atomics:add_get(Seq, 1, 1),
            Parent ! {N2, <<"end">>},
            pi_tool:text(<<"done">>)
        end
    ),
    Agent = start_agent([
        {model, model()},
        {tools, [Parallel]},
        {stream_fn,
            scripted([
                {call_tools, [
                    {<<"concurrent">>, #{}},
                    {<<"concurrent">>, #{}}
                ]},
                {say, <<"both done">>}
            ])}
    ]),
    pi_agent:prompt_sync(Agent, <<"Run twice">>),
    Log = [Entry || {_N, Entry} <- lists:sort(flush_log())],
    ?assertEqual([<<"start">>, <<"start">>, <<"end">>, <<"end">>], Log).

sequential_override_test() ->
    Parent = self(),
    Seq = atomics:new(1, []),
    Serial = pi_tool:build(
        <<"serial">>,
        <<"Forces sequential execution">>,
        pi_schema:obj([]),
        fun(_Context) ->
            N1 = atomics:add_get(Seq, 1, 1),
            Parent ! {N1, <<"start">>},
            N2 = atomics:add_get(Seq, 1, 1),
            Parent ! {N2, <<"end">>},
            pi_tool:text(<<"done">>)
        end,
        [{execution_mode, sequential}]
    ),
    Agent = start_agent([
        {model, model()},
        {tools, [Serial]},
        {stream_fn,
            scripted([
                {call_tools, [
                    {<<"serial">>, #{}},
                    {<<"serial">>, #{}}
                ]},
                {say, <<"done">>}
            ])}
    ]),
    pi_agent:prompt_sync(Agent, <<"Run twice">>),
    Log = [Entry || {_N, Entry} <- lists:sort(flush_log())],
    ?assertEqual([<<"start">>, <<"end">>, <<"start">>, <<"end">>], Log).

steering_test() ->
    Before = fun(_Context, _Signal) ->
        pi_agent:steer(steering_agent, pi_message:user(<<"steer from hook">>)),
        nil
    end,
    Agent = start_agent([
        {name, steering_agent},
        {model, model()},
        {tools, [echo_tool()]},
        {before_tool_call, Before},
        {steering_mode, one_at_a_time},
        {stream_fn,
            scripted([
                {call_tools, [{<<"echo">>, #{<<"text">> => <<"x">>}}]},
                {say, <<"after steering">>}
            ])}
    ]),
    pi_agent:prompt_sync(Agent, <<"start">>),
    Roles = lists:append([
        case maps:get(type, M, undefined) of
            user -> [<<"user:", (pi_message:text(M))/binary>>];
            assistant -> [<<"assistant:", (pi_message:text(M))/binary>>];
            _ -> []
        end
     || M <- pi_agent:messages(Agent)
    ]),
    ?assert(lists:member(<<"user:steer from hook">>, Roles)).

finish_turn_end_test() ->
    Agent = start_agent([
        {model, model()},
        {tools, [echo_tool()]},
        {finish_turn, fun(_Turn, _Signal) -> 'end' end},
        {stream_fn,
            scripted([
                {call_tools, [{<<"echo">>, #{<<"text">> => <<"x">>}}]},
                {say, <<"should not run">>}
            ])}
    ]),
    pi_agent:prompt_sync(Agent, <<"start">>),
    Texts = [
        pi_message:text(M)
     || M <- pi_agent:messages(Agent),
        maps:get(type, M, undefined) =:= assistant
    ],
    ?assertNot(lists:member(<<"should not run">>, Texts)).

error_and_abort_test() ->
    Agent = start_agent([
        {model, model()},
        {stream_fn, scripted([{fail, <<"provider exploded">>}])}
    ]),
    pi_agent:prompt_sync(Agent, <<"fail">>),
    ?assertEqual(error, maps:get(stop_reason, last_assistant(Agent))),
    ?assertNotEqual(nil, pi_agent:error(Agent)),
    Aborted = start_agent([{model, model()}, {stream_fn, scripted([cancel])}]),
    pi_agent:prompt_sync(Aborted, <<"cancel">>),
    ?assertEqual(aborted, maps:get(stop_reason, last_assistant(Aborted))).

continue_with_queue_test() ->
    Agent = start_agent([
        {model, model()},
        {messages, [pi_message:assistant_text(<<"partial">>)]},
        {stream_fn, scripted([{say, <<"continued">>}])}
    ]),
    pi_agent:steer(Agent, pi_message:user(<<"please continue">>)),
    pi_agent:continue_sync(Agent),
    ?assertEqual(<<"continued">>, pi_message:text(last_assistant(Agent))).

transform_and_convert_test() ->
    Parent = self(),
    Base = scripted([{say, <<"ok">>}]),
    StreamFn = fun(Model, Context, Options, Emit) ->
        Parent ! {seen, maps:get(messages, Context)},
        Base(Model, Context, Options, Emit)
    end,
    Convert = fun(Messages) ->
        [M || M <- Messages, maps:get(type, M, undefined) =/= custom]
    end,
    Agent = start_agent([
        {model, model()},
        {stream_fn, StreamFn},
        {convert_to_llm, Convert},
        {messages, [
            pi_message:custom(<<"notification">>, <<"hello">>, 0.0),
            pi_message:user_parts([{text, <<"hi">>}], 0.0)
        ]}
    ]),
    pi_agent:prompt_sync(Agent, <<"there">>),
    receive
        {seen, Seen} ->
            Roles = [pi_message:role(M) || M <- Seen],
            ?assertNot(lists:member(<<"notification">>, Roles))
    after 1000 ->
        ?assert(false)
    end.

builtin_tools_set_test() ->
    Names = [maps:get(name, T) || T <- pi_builtin_tools:create()],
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
