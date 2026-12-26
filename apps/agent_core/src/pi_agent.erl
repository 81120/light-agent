-module(pi_agent).

-behaviour(gen_server).

-export([
    start_link/1,
    subscribe/2,
    steer/2,
    follow_up/2,
    clear_steering_queue/1,
    clear_follow_up_queue/1,
    clear_all_queues/1,
    peek_queued_messages/1,
    set_steering_mode/2,
    set_follow_up_mode/2,
    abort/1,
    reset/1,
    messages/1,
    set_messages/2,
    tools/1,
    streaming/1,
    error/1,
    prompt/2,
    prompt_message/2,
    prompt_sync/2,
    prompt_message_sync/2,
    continue/1,
    continue_sync/1
]).

-export([init/1, handle_call/3, handle_cast/2, handle_info/2]).

-record #state{
    model,
    tools,
    messages,
    system_prompt,
    streaming_message,
    error_message,
    convert_to_llm,
    transform_context,
    stream_fn,
    get_api_key,
    api_key,
    temperature,
    session_id,
    before_tool_call,
    after_tool_call,
    finish_turn,
    tool_execution,
    max_turns,
    steering,
    follow_up,
    active_signal,
    run_ref,
    last_result,
    listeners = [],
    next_listener_id = 0,
    is_streaming = false,
    waiters = []
}.

-export_type([agent/0, option/0, listener/0]).

-type agent() :: pid() | atom().
-type listener() :: pid() | fun((term()) -> any()).
-type option() :: {atom(), term()}.
-type queue_mode() :: one_at_a_time | all.
-type state() :: #state{}.

-spec start_link([option()]) -> {ok, pid()} | {error, term()} | ignore.
-spec subscribe(agent(), listener()) -> fun(() -> ok).
-spec steer(agent(), pi_message:message()) -> ok.
-spec follow_up(agent(), pi_message:message()) -> ok.
-spec clear_steering_queue(agent()) -> ok.
-spec clear_follow_up_queue(agent()) -> ok.
-spec clear_all_queues(agent()) -> ok.
-spec peek_queued_messages(agent()) -> [pi_message:message()].
-spec set_steering_mode(agent(), queue_mode()) -> ok.
-spec set_follow_up_mode(agent(), queue_mode()) -> ok.
-spec abort(agent()) -> ok.
-spec reset(agent()) -> ok.
-spec messages(agent()) -> [pi_message:message()].
-spec set_messages(agent(), [pi_message:message()]) -> ok.
-spec tools(agent()) -> [pi_tool:tool()].
-spec streaming(agent()) -> boolean().
-spec error(agent()) -> binary() | nil.
-spec prompt(agent(), binary()) -> ok.
-spec prompt_message(agent(), pi_message:message()) -> ok.
-spec prompt_sync(agent(), binary()) -> [pi_message:message()].
-spec prompt_message_sync(agent(), pi_message:message()) ->
    [pi_message:message()].
-spec continue(agent()) -> ok.
-spec continue_sync(agent()) -> [pi_message:message()].

-spec init([option()]) -> {ok, state()}.
-spec handle_call(term(), {pid(), term()}, state()) ->
    {reply, term(), state()} | {noreply, state()}.
-spec handle_cast(term(), state()) -> {noreply, state()}.
-spec handle_info(term(), state()) -> {noreply, state()}.

start_link(Opts) ->
    case proplists:get_value(name, Opts) of
        undefined -> gen_server:start_link(?MODULE, Opts, []);
        Name -> gen_server:start_link({local, Name}, ?MODULE, Opts, [])
    end.

subscribe(Agent, Listener) ->
    Id = gen_server:call(Agent, {subscribe, Listener}),
    fun() -> gen_server:cast(Agent, {unsubscribe, Id}) end.

steer(Agent, Message) ->
    gen_server:call(Agent, {enqueue, steering, Message}).

follow_up(Agent, Message) ->
    gen_server:call(Agent, {enqueue, follow_up, Message}).

clear_steering_queue(Agent) ->
    gen_server:call(Agent, {clear_queue, steering}).

clear_follow_up_queue(Agent) ->
    gen_server:call(Agent, {clear_queue, follow_up}).

clear_all_queues(Agent) ->
    clear_steering_queue(Agent),
    clear_follow_up_queue(Agent).

peek_queued_messages(Agent) ->
    gen_server:call(Agent, peek_queued_messages).

set_steering_mode(Agent, Mode) ->
    gen_server:call(Agent, {set_queue_mode, steering, Mode}).

set_follow_up_mode(Agent, Mode) ->
    gen_server:call(Agent, {set_queue_mode, follow_up, Mode}).

abort(Agent) ->
    gen_server:call(Agent, abort).

reset(Agent) ->
    gen_server:call(Agent, reset).

messages(Agent) ->
    gen_server:call(Agent, messages).

set_messages(Agent, Messages) when is_list(Messages) ->
    gen_server:call(Agent, {set_messages, Messages}).

tools(Agent) ->
    gen_server:call(Agent, tools).

streaming(Agent) ->
    gen_server:call(Agent, 'streaming?').

error(Agent) ->
    gen_server:call(Agent, error).

prompt(Agent, Text) ->
    prompt_message(Agent, pi_message:user(Text)).

prompt_message(Agent, Message) ->
    run(Agent, [Message]).

prompt_sync(Agent, Text) ->
    prompt_message_sync(Agent, pi_message:user(Text)).

prompt_message_sync(Agent, Message) ->
    prompt_message(Agent, Message),
    await_run(Agent).

continue(Agent) ->
    run_continue(Agent).

continue_sync(Agent) ->
    continue(Agent),
    await_run(Agent).

init(Opts) ->
    StreamFn = pl(stream_fn, Opts),
    SystemPrompt = pl(system_prompt, Opts, <<>>),
    Messages = pl(messages, Opts, []),
    InitialMessages =
        case Messages of
            [First | _] ->
                case maps:get(type, First, undefined) =:= system of
                    true -> Messages;
                    false -> maybe_system(SystemPrompt, Messages)
                end;
            [] ->
                maybe_system(SystemPrompt, Messages)
        end,
    {ok, #state{
        model = pl(model, Opts, pi_model:default()),
        tools = pl(tools, Opts, []),
        messages = InitialMessages,
        system_prompt = SystemPrompt,
        streaming_message = nil,
        error_message = nil,
        convert_to_llm =
            pl(convert_to_llm, Opts, fun pi_message:default_convert_to_llm/1),
        transform_context = pl(transform_context, Opts),
        stream_fn = StreamFn,
        get_api_key = pl(get_api_key, Opts),
        api_key = pl(api_key, Opts),
        temperature = pl(temperature, Opts),
        session_id = pl(session_id, Opts),
        before_tool_call = pl(before_tool_call, Opts),
        after_tool_call = pl(after_tool_call, Opts),
        finish_turn = pl(finish_turn, Opts),
        tool_execution = pl(tool_execution, Opts, parallel),
        max_turns = pl(max_turns, Opts, 100),
        steering = #{
            items => [], mode => pl(steering_mode, Opts, one_at_a_time)
        },
        follow_up = #{
            items => [], mode => pl(follow_up_mode, Opts, one_at_a_time)
        },
        active_signal = nil,
        run_ref = nil,
        last_result = nil
    }}.

maybe_system(<<>>, Messages) ->
    Messages;
maybe_system(SystemPrompt, Messages) ->
    [pi_message:system(SystemPrompt) | Messages].

handle_call(
    {subscribe, Listener},
    _From,
    #state{next_listener_id = Id, listeners = Listeners} = State
) ->
    {reply, Id, State#state{
        next_listener_id = Id + 1, listeners = Listeners ++ [{Id, Listener}]
    }};
handle_call({enqueue, Key, Message}, _From, State) ->
    Queue = queue_of(Key, State),
    {reply, ok,
        set_queue(
            Key, Queue#{items := maps:get(items, Queue) ++ [Message]}, State
        )};
handle_call({clear_queue, Key}, _From, State) ->
    Queue = queue_of(Key, State),
    {reply, ok, set_queue(Key, Queue#{items := []}, State)};
handle_call({set_queue_mode, Key, Mode}, _From, State) ->
    Queue = queue_of(Key, State),
    {reply, ok, set_queue(Key, Queue#{mode := Mode}, State)};
handle_call({drain_queue, Key}, _From, State) ->
    {Drained, State1} = drain_state(State, Key),
    {reply, Drained, State1};
handle_call(peek_queued_messages, _From, State) ->
    {reply,
        queue_peek(State#state.steering) ++ queue_peek(State#state.follow_up),
        State};
handle_call(abort, _From, #state{active_signal = Signal} = State) ->
    case Signal of
        nil -> ok;
        _ -> pi_signal:abort(Signal)
    end,
    {reply, ok, State};
handle_call(reset, _From, State) ->
    Messages =
        case State#state.system_prompt of
            <<>> -> [];
            Prompt -> [pi_message:system(Prompt)]
        end,
    {reply, ok, State#state{
        messages = Messages,
        streaming_message = nil,
        error_message = nil,
        steering = (State#state.steering)#{items := []},
        follow_up = (State#state.follow_up)#{items := []}
    }};
handle_call(messages, _From, State) ->
    {reply, State#state.messages, State};
handle_call({set_messages, Messages}, _From, State) ->
    {reply, ok, State#state{messages = Messages}};
handle_call(tools, _From, State) ->
    {reply, State#state.tools, State};
handle_call('streaming?', _From, State) ->
    {reply, State#state.is_streaming, State};
handle_call(error, _From, State) ->
    {reply, State#state.error_message, State};
handle_call({prompt, _Prompts}, _From, #state{is_streaming = true} = State) ->
    {reply, {error, <<"Agent is already streaming">>}, State};
handle_call({prompt, Prompts}, _From, State) ->
    {reply, ok, spawn_run(State, Prompts)};
handle_call(continue, _From, #state{is_streaming = true} = State) ->
    {reply, {error, <<"Agent is already streaming">>}, State};
handle_call(continue, _From, State) ->
    case lists:reverse(State#state.messages) of
        [] ->
            {reply, {error, <<"Cannot continue: no messages in context">>},
                State};
        [First | _] ->
            case maps:get(type, First, undefined) =:= assistant of
                true ->
                    Key =
                        case queue_peek(State#state.steering) of
                            [] -> follow_up;
                            _ -> steering
                        end,
                    {Batch, State1} = drain_state(State, Key),
                    case Batch of
                        [] ->
                            {reply,
                                {error,
                                    <<"Cannot continue from an assistant message">>},
                                State1};
                        _ ->
                            {reply, ok, spawn_run(State1, Batch)}
                    end;
                false ->
                    {reply, ok, spawn_run(State, [])}
            end
    end;
handle_call(await_run, _From, #state{run_ref = nil} = State) ->
    {reply, {ok, State#state.last_result}, State};
handle_call(await_run, From, State) ->
    {noreply, State#state{waiters = [From | State#state.waiters]}}.

handle_cast({unsubscribe, Id}, State) ->
    Listeners = [
        Entry
     || Entry = {EntryId, _} <- State#state.listeners, EntryId =/= Id
    ],
    {noreply, State#state{listeners = Listeners}}.

handle_info({loop_event, Event}, State) ->
    {noreply, fan_out(apply_event(State, Event), Event)};
handle_info({stream_event, Event}, State) ->
    case pi_loop:partial(Event) of
        nil ->
            {noreply, State};
        Message ->
            case State#state.streaming_message of
                nil ->
                    {noreply,
                        fan_out(
                            State#state{streaming_message = Message},
                            {message_start, Message}
                        )};
                _Partial ->
                    {noreply,
                        fan_out(
                            State#state{streaming_message = Message},
                            {message_update, Message, Event}
                        )}
            end
    end;
handle_info({run_finished, Result}, State) ->
    State1 = cleanup_run(State),
    {Reply, State2} =
        case Result of
            {ok, NewMessages} ->
                {{ok, NewMessages}, State1#state{last_result = NewMessages}};
            {raised, Class, Error, Stack} ->
                {{raised, Class, Error, Stack}, State1#state{
                    last_result = [], error_message = exception_message(Error)
                }}
        end,
    {noreply, reply_waiters(State2, Reply)};
handle_info(
    {'DOWN', Ref, process, _Pid, Reason}, #state{run_ref = Ref} = State
) ->
    State1 = cleanup_run(State),
    State2 = State1#state{
        error_message = <<"Agent run crashed: ", (format_term(Reason))/binary>>,
        last_result = []
    },
    {noreply, reply_waiters(State2, {crashed, Reason})};
handle_info(_Message, State) ->
    {noreply, State}.

run(Agent, Prompts) ->
    case gen_server:call(Agent, {prompt, Prompts}) of
        ok -> ok;
        {error, Message} -> erlang:error(Message)
    end.

run_continue(Agent) ->
    case gen_server:call(Agent, continue) of
        ok -> ok;
        {error, Message} -> erlang:error(Message)
    end.

await_run(Agent) ->
    case gen_server:call(Agent, await_run, infinity) of
        {ok, Result} ->
            Result;
        {raised, Class, Error, Stack} ->
            erlang:raise(Class, Error, Stack);
        {crashed, Reason} ->
            erlang:error(
                <<"Agent run crashed: ", (format_term(Reason))/binary>>
            )
    end.

spawn_run(State, Prompts) ->
    Agent = self(),
    Signal = pi_signal:create(),
    Model = State#state.model,
    MaxTokens = maps:get(max_tokens, Model),
    MaxTokensOverride =
        case MaxTokens > 0 of
            true -> MaxTokens;
            false -> nil
        end,
    StreamOptions =
        #{
            api_key => api_key(State),
            temperature => State#state.temperature,
            max_tokens_override => MaxTokensOverride,
            session_id => State#state.session_id,
            signal => Signal
        },
    Config =
        #{
            model => Model,
            stream_fn => State#state.stream_fn,
            stream_options => StreamOptions,
            convert_to_llm => State#state.convert_to_llm,
            transform_context => State#state.transform_context,
            before_tool_call => State#state.before_tool_call,
            after_tool_call => State#state.after_tool_call,
            finish_turn => State#state.finish_turn,
            drain_steering => fun() ->
                gen_server:call(Agent, {drain_queue, steering})
            end,
            drain_follow_up => fun() ->
                gen_server:call(Agent, {drain_queue, follow_up})
            end,
            tool_execution => State#state.tool_execution,
            max_turns => State#state.max_turns
        },
    Context = llm_context(State#state.messages, State#state.tools),
    Emit = fun(Event) -> erlang:send(Agent, {loop_event, Event}) end,
    {ok, Pid} =
        pi_core_sup:start_task(fun() ->
            Result =
                try
                    {ok,
                        pi_loop:run(
                            Config, Agent, Context, Signal, Emit, Prompts
                        )}
                catch
                    Class:Reason:Stack -> {raised, Class, Reason, Stack}
                end,
            erlang:send(Agent, {run_finished, Result})
        end),
    Ref = erlang:monitor(process, Pid),
    State#state{is_streaming = true, active_signal = Signal, run_ref = Ref}.

api_key(#state{get_api_key = nil} = State) ->
    State#state.api_key;
api_key(#state{get_api_key = Get} = State) ->
    Get(maps:get(provider, State#state.model)).

apply_event(State, {message_start, Message}) ->
    case maps:get(type, Message, undefined) =:= assistant of
        true -> State#state{streaming_message = Message};
        false -> State
    end;
apply_event(State, {message_update, Message, _Event}) ->
    case maps:get(type, Message, undefined) =:= assistant of
        true -> State#state{streaming_message = Message};
        false -> State
    end;
apply_event(State, {message_end, Message}) ->
    case maps:get(type, Message, undefined) =:= assistant of
        true ->
            ErrorMessage =
                case maps:get(stop_reason, Message) of
                    aborted ->
                        or_default(
                            maps:get(error_message, Message),
                            <<"Operation aborted">>
                        );
                    error ->
                        or_default(
                            maps:get(error_message, Message),
                            <<"Model request failed">>
                        );
                    _ ->
                        State#state.error_message
                end,
            State#state{
                streaming_message = nil,
                error_message = ErrorMessage,
                messages = State#state.messages ++ [Message]
            };
        false ->
            State#state{messages = State#state.messages ++ [Message]}
    end;
apply_event(State, agent_start) ->
    State#state{error_message = nil};
apply_event(State, _Event) ->
    State.

fan_out(State, Event) ->
    lists:foreach(
        fun({_Id, Listener}) -> deliver(Listener, Event) end,
        State#state.listeners
    ),
    State.

deliver(Listener, Event) when is_pid(Listener) ->
    erlang:send(Listener, {agent_event, Event});
deliver(Listener, Event) when is_function(Listener, 1) ->
    Listener(Event).

cleanup_run(State) ->
    case State#state.run_ref of
        nil -> ok;
        Ref -> erlang:demonitor(Ref, [flush])
    end,
    State#state{
        is_streaming = false,
        active_signal = nil,
        streaming_message = nil,
        run_ref = nil
    }.

reply_waiters(State, Reply) ->
    lists:foreach(
        fun(From) -> gen_server:reply(From, Reply) end, State#state.waiters
    ),
    State#state{waiters = []}.

drain_state(State, Key) ->
    Queue = queue_of(Key, State),
    {Drained, Queue1} = queue_drain(Queue),
    {Drained, set_queue(Key, Queue1, State)}.

queue_of(steering, State) -> State#state.steering;
queue_of(follow_up, State) -> State#state.follow_up.

set_queue(steering, Queue, State) -> State#state{steering = Queue};
set_queue(follow_up, Queue, State) -> State#state{follow_up = Queue}.

queue_peek(#{items := Items, mode := all}) ->
    Items;
queue_peek(#{items := [], mode := one_at_a_time}) ->
    [];
queue_peek(#{items := [First | _], mode := one_at_a_time}) ->
    [First].

queue_drain(Queue) ->
    Drained = queue_peek(Queue),
    {Drained, Queue#{
        items := lists:nthtail(length(Drained), maps:get(items, Queue))
    }}.

llm_context(Messages, Tools) ->
    pi_llm_context:new(Messages, Tools).

pl(Key, Opts) ->
    case lists:keyfind(Key, 1, Opts) of
        {Key, Value} -> Value;
        false -> nil
    end.

pl(Key, Opts, Default) ->
    case lists:keyfind(Key, 1, Opts) of
        {Key, Value} -> Value;
        false -> Default
    end.

or_default(undefined, Default) -> Default;
or_default(nil, Default) -> Default;
or_default(Value, _Default) -> Value.

exception_message(#{message := M}) when is_binary(M) ->
    M;
exception_message(Reason) ->
    format_term(Reason).

format_term(Term) ->
    unicode:characters_to_binary(io_lib:format("~p", [Term])).
