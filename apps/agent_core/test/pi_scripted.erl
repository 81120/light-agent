-module(pi_scripted).

-export([start_link/1, start_link/2]).

start_link(Steps) ->
    start_link(Steps, []).

start_link(Steps, Opts) ->
    ChunkSize = opt(chunk_size, Opts, 8),
    Pid = spawn_link(fun() ->
        loop(#{steps => Steps, chunk_size => ChunkSize, next_id => 0})
    end),
    {ok, fun(Model, Context, Options, Emit) ->
        call(Pid, {stream, Model, Context, Options, Emit})
    end}.

call(Pid, Request) ->
    Pid ! {call, self(), Request},
    receive
        {reply, Pid, Reply} -> Reply
    after infinity ->
        {error, timeout}
    end.

loop(State) ->
    receive
        {call, From, {stream, Model, _Context, Options, Emit}} ->
            {Message, State1} = handle(Model, Options, Emit, State),
            From ! {reply, self(), Message},
            loop(State1);
        stop ->
            ok
    after infinity ->
        ok
    end.

handle(Model, Options, Emit, State) ->
    Signal = maps:get(signal, Options, nil),
    Steps = maps:get(steps, State),
    IsAborted = Signal =/= nil andalso pi_signal:aborted(Signal),
    case true of
        _ when IsAborted ->
            {aborted(Model, Emit), State};
        _ when Steps =:= [] ->
            {
                failed(Model, <<"Scripted provider script exhausted">>, Emit),
                State
            };
        _ ->
            [Step | Rest] = Steps,
            {Message, NextId} =
                case Step of
                    cancel ->
                        {aborted(Model, Emit), maps:get(next_id, State)};
                    {fail, Text} ->
                        {failed(Model, Text, Emit), maps:get(next_id, State)};
                    {say, Text} ->
                        {
                            say(Model, Text, maps:get(chunk_size, State), Emit),
                            maps:get(next_id, State)
                        };
                    {call_tools, Calls} ->
                        call_tools(Model, Calls, maps:get(next_id, State), Emit)
                end,
            {Message, State#{steps := Rest, next_id := NextId}}
    end.

aborted(Model, Emit) ->
    Message = assistant(Model, [], [
        {stop_reason, aborted}, {error_message, <<"Operation aborted">>}
    ]),
    Emit({assistant_error, aborted, Message}),
    Message.

failed(Model, Text, Emit) ->
    Message = assistant(Model, [], [{stop_reason, error}, {error_message, Text}]),
    Emit({assistant_error, error, Message}),
    Message.

assistant(Model, Content, Opts) ->
    #{
        type => assistant,
        content => Content,
        api => maps:get(api, Model),
        provider => maps:get(provider, Model),
        model => maps:get(model_id, Model),
        usage => pi_usage:empty(),
        stop_reason => opt(stop_reason, Opts, stop),
        error_message => opt(error_message, Opts, nil),
        timestamp => pi_message:now()
    }.

say(Model, Text, ChunkSize, Emit) ->
    Emit({assistant_start, assistant(Model, [{text, <<>>}], [])}),
    Buffer = stream_text(Model, Text, ChunkSize, 0, <<>>, Emit),
    Emit({text_end, 0, Buffer, assistant(Model, [{text, Buffer}], [])}),
    Final = assistant(Model, [{text, Text}], []),
    Emit({assistant_done, stop, Final}),
    Final.

stream_text(_Model, Text, _ChunkSize, Offset, Buffer, _Emit) when
    Offset >= byte_size(Text)
->
    Buffer;
stream_text(Model, Text, ChunkSize, Offset, Buffer, Emit) ->
    Count = min(ChunkSize, byte_size(Text) - Offset),
    Delta = binary_part(Text, Offset, Count),
    case Offset of
        0 -> Emit({text_start, 0, assistant(Model, [{text, Buffer}], [])});
        _ -> ok
    end,
    Buffer1 = <<Buffer/binary, Delta/binary>>,
    Emit({text_delta, 0, Delta, assistant(Model, [{text, Buffer1}], [])}),
    stream_text(Model, Text, ChunkSize, Offset + Count, Buffer1, Emit).

call_tools(Model, Calls, NextId0, Emit) ->
    Emit({assistant_start, assistant(Model, [], [])}),
    {Content, NextId} =
        lists:foldl(
            fun({Name, Arguments}, {Acc, Id}) ->
                Id1 = Id + 1,
                Call = pi_message:tool_call(
                    <<"call_", (integer_to_binary(Id1))/binary>>,
                    Name,
                    Arguments,
                    nil
                ),
                Index = length(Acc),
                Placeholder = assistant(
                    Model, Acc ++ [{tool_call, Call#{arguments := #{}}}], []
                ),
                Emit({toolcall_start, Index, Placeholder}),
                Acc1 = Acc ++ [{tool_call, Call}],
                Emit({toolcall_end, Index, Call, assistant(Model, Acc1, [])}),
                {Acc1, Id1}
            end,
            {[], NextId0},
            Calls
        ),
    Final = assistant(Model, Content, [{stop_reason, tool_use}]),
    Emit({assistant_done, tool_use, Final}),
    {Final, NextId}.

opt(Key, Opts, Default) ->
    case lists:keyfind(Key, 1, Opts) of
        {Key, Value} -> Value;
        false -> Default
    end.
