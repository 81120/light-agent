-module(pi_openai_stream).

-export([new/1, chunk/3, finish/3]).

-export_type([stream/0]).

-type stream() :: map().

-spec new(pi_model:model()) -> stream().
-spec chunk(stream(), binary(), fun((term()) -> any())) -> stream().
-spec finish(stream(), pi_signal:signal(), fun((term()) -> any())) ->
    pi_message:message().

new(Model) ->
    #{model => Model, sse => pi_sse:new(), acc => new_acc()}.

chunk(#{sse := Sse, acc := Acc, model := Model} = Stream, Data, Emit) ->
    {Lines, Sse1} = pi_sse:feed(Sse, Data),
    Acc1 = lists:foldl(
        fun(Line, A) -> handle_line(A, Line, Model, Emit) end, Acc, Lines
    ),
    Stream#{sse := Sse1, acc := Acc1}.

finish(#{model := Model} = Stream, Signal, Emit) ->
    case pi_signal:aborted(Signal) of
        true ->
            Message = pi_openai:error_message(
                Model, aborted, <<"Operation aborted">>
            ),
            Emit({assistant_error, aborted, Message}),
            Message;
        false ->
            finish_stream(Stream, Emit)
    end.

finish_stream(#{model := Model, acc := Acc0}, Emit) ->
    Acc = ensure_started(Acc0, Model, Emit),
    case maps:get(has_thinking, Acc) of
        true ->
            Emit(
                {thinking_end, 0, maps:get(thinking, Acc), partial(Acc, Model)}
            );
        false ->
            ok
    end,
    case maps:get(has_text, Acc) of
        true ->
            Emit(
                {text_end, maps:get(text_index, Acc), maps:get(text, Acc),
                    partial(Acc, Model)}
            );
        false ->
            ok
    end,
    lists:foreach(
        fun(Tool) ->
            {Arguments, ArgumentsError} = pi_openai:parse_arguments(
                maps:get(args, Tool)
            ),
            Call = tool_call(Tool, Arguments, ArgumentsError),
            Emit(
                {toolcall_end, maps:get(index, Tool), Call, partial(Acc, Model)}
            )
        end,
        ordered_tools(Acc)
    ),
    Reason = stop_reason(Acc),
    Final =
        #{
            type => assistant,
            content => partial_content(Acc),
            api => maps:get(api, Model),
            provider => maps:get(provider, Model),
            model => maps:get(model_id, Model),
            usage => maps:get(usage, Acc),
            stop_reason => Reason,
            error_message =>
                case Reason of
                    error ->
                        <<"Response was blocked by the provider's content filter">>;
                    _ ->
                        nil
                end,
            timestamp => pi_message:now()
        },
    Emit({assistant_done, Reason, Final}),
    Final.

stop_reason(Acc) ->
    Tools = maps:get(tools, Acc),
    case maps:get(finish_reason, Acc) of
        <<"tool_calls">> ->
            tool_use;
        <<"function_call">> ->
            tool_use;
        <<"length">> ->
            length;
        <<"content_filter">> ->
            error;
        _Other ->
            case map_size(Tools) of
                0 -> stop;
                _ -> tool_use
            end
    end.

handle_line(Acc, Line0, Model, Emit) ->
    Line = string:trim(Line0),
    case starts_with(Line, <<"data:">>) of
        false ->
            Acc;
        true ->
            Payload = string:trim(binary_part(Line, 5, byte_size(Line) - 5)),
            case Payload of
                <<"[DONE]">> ->
                    Acc;
                _ ->
                    try json:decode(Payload) of
                        Json when is_map(Json) ->
                            handle_chunk(Acc, Json, Model, Emit);
                        _Other ->
                            Acc
                    catch
                        _:_ -> Acc
                    end
            end
    end.

handle_chunk(Acc, Json, Model, Emit) ->
    Acc1 =
        case maps:find(<<"usage">>, Json) of
            {ok, Usage} -> Acc#{usage := pi_openai:usage_of_json(Usage)};
            error -> Acc
        end,
    case maps:get(<<"choices">>, Json, nil) of
        [Choice | _Rest] when is_map(Choice) ->
            Acc2 = handle_choice(Acc1, Choice, Model, Emit),
            case maps:get(<<"finish_reason">>, Choice, nil) of
                Reason when is_binary(Reason) -> Acc2#{finish_reason := Reason};
                _ -> Acc2
            end;
        _Other ->
            Acc1
    end.

handle_choice(Acc, Choice, Model, Emit) ->
    case maps:get(<<"delta">>, Choice, nil) of
        Delta when is_map(Delta) ->
            Acc1 = ensure_started(Acc, Model, Emit),
            Acc2 =
                case maps:get(<<"reasoning_content">>, Delta, nil) of
                    Content when is_binary(Content), Content =/= <<>> ->
                        add_thinking(Acc1, Content, Model, Emit);
                    _ ->
                        Acc1
                end,
            Acc3 =
                case maps:get(<<"content">>, Delta, nil) of
                    Content2 when is_binary(Content2), Content2 =/= <<>> ->
                        add_text(Acc2, Content2, Model, Emit);
                    _ ->
                        Acc2
                end,
            case maps:get(<<"tool_calls">>, Delta, nil) of
                Calls when is_list(Calls) ->
                    lists:foldl(
                        fun(Call, A) ->
                            handle_tool_delta(A, Call, Model, Emit)
                        end,
                        Acc3,
                        Calls
                    );
                _ ->
                    Acc3
            end;
        _ ->
            Acc
    end.

handle_tool_delta(Acc, Json, Model, Emit) ->
    Index =
        case maps:get(<<"index">>, Json, nil) of
            Value when is_integer(Value) -> Value;
            _ -> 0
        end,
    Tools = maps:get(tools, Acc),
    Tool0 =
        case maps:find(Index, Tools) of
            {ok, Existing} ->
                Existing;
            error ->
                #{
                    id => <<>>,
                    index => Index,
                    name => <<>>,
                    args => <<>>,
                    started => false
                }
        end,
    Tool1 =
        case maps:get(<<"id">>, Json, nil) of
            Id when is_binary(Id) -> Tool0#{id := Id};
            _ -> Tool0
        end,
    {Tool2, Delta} =
        case maps:get(<<"function">>, Json, nil) of
            Function when is_map(Function) ->
                ToolA =
                    case maps:get(<<"name">>, Function, nil) of
                        Name when is_binary(Name), Name =/= <<>> ->
                            Tool1#{name := Name};
                        _ ->
                            Tool1
                    end,
                DeltaA =
                    case maps:get(<<"arguments">>, Function, nil) of
                        Args when is_binary(Args) -> Args;
                        _ -> nil
                    end,
                {ToolA, DeltaA};
            _ ->
                {Tool1, nil}
        end,
    Acc1 =
        case maps:get(started, Tool2) of
            true ->
                Acc#{tools := Tools#{Index => Tool2}};
            false ->
                ToolStarted = Tool2#{started := true},
                AccA = Acc#{tools := Tools#{Index => ToolStarted}},
                AccB = ensure_started(AccA, Model, Emit),
                Emit({toolcall_start, Index, partial(AccB, Model)}),
                AccB
        end,
    case Delta of
        nil ->
            Acc1;
        _ ->
            Current = maps:get(Index, maps:get(tools, Acc1)),
            Updated = Current#{
                args := <<(maps:get(args, Current))/binary, Delta/binary>>
            },
            Acc2 = Acc1#{tools := (maps:get(tools, Acc1))#{Index => Updated}},
            Emit({toolcall_delta, Index, Delta, partial(Acc2, Model)}),
            Acc2
    end.

add_text(Acc, Delta, Model, Emit) ->
    Acc1 = ensure_started(Acc, Model, Emit),
    case maps:get(has_text, Acc1) of
        true ->
            Acc2 = Acc1#{
                text := <<(maps:get(text, Acc1))/binary, Delta/binary>>
            },
            Emit(
                {text_delta, maps:get(text_index, Acc2), Delta,
                    partial(Acc2, Model)}
            ),
            Acc2;
        false ->
            TextIndex =
                case maps:get(has_thinking, Acc1) of
                    true -> 1;
                    false -> 0
                end,
            Acc2 = Acc1#{has_text := true, text_index := TextIndex},
            Emit({text_start, TextIndex, partial(Acc2, Model)}),
            Acc3 = Acc2#{
                text := <<(maps:get(text, Acc2))/binary, Delta/binary>>
            },
            Emit({text_delta, TextIndex, Delta, partial(Acc3, Model)}),
            Acc3
    end.

add_thinking(Acc, Delta, Model, Emit) ->
    Acc1 = ensure_started(Acc, Model, Emit),
    case maps:get(has_thinking, Acc1) of
        true ->
            Acc2 = Acc1#{
                thinking := <<(maps:get(thinking, Acc1))/binary, Delta/binary>>
            },
            Emit({thinking_delta, 0, Delta, partial(Acc2, Model)}),
            Acc2;
        false ->
            Acc2 = Acc1#{has_thinking := true},
            Emit({thinking_start, 0, partial(Acc2, Model)}),
            Acc3 = Acc2#{
                thinking := <<(maps:get(thinking, Acc2))/binary, Delta/binary>>
            },
            Emit({thinking_delta, 0, Delta, partial(Acc3, Model)}),
            Acc3
    end.

new_acc() ->
    #{
        text => <<>>,
        thinking => <<>>,
        has_text => false,
        has_thinking => false,
        text_index => 0,
        tools => #{},
        finish_reason => nil,
        usage => pi_usage:empty(),
        started => false
    }.

ensure_started(#{started := true} = Acc, _Model, _Emit) ->
    Acc;
ensure_started(Acc, Model, Emit) ->
    Started = Acc#{started := true},
    Emit({assistant_start, partial(Started, Model)}),
    Started.

partial(Acc, Model) ->
    #{
        type => assistant,
        content => partial_content(Acc),
        api => maps:get(api, Model),
        provider => maps:get(provider, Model),
        model => maps:get(model_id, Model),
        usage => maps:get(usage, Acc),
        stop_reason => pending,
        error_message => nil,
        timestamp => pi_message:now()
    }.

partial_content(Acc) ->
    Blocks0 =
        case maps:get(has_thinking, Acc) of
            true -> [{thinking, maps:get(thinking, Acc), nil}];
            false -> []
        end,
    Blocks1 =
        case maps:get(has_text, Acc) of
            true -> Blocks0 ++ [{text, maps:get(text, Acc)}];
            false -> Blocks0
        end,
    ToolBlocks = [tool_block(Tool) || Tool <- ordered_tools(Acc)],
    Blocks1 ++ ToolBlocks.

ordered_tools(Acc) ->
    [
        Tool
     || {_Index, Tool} <- lists:keysort(1, maps:to_list(maps:get(tools, Acc)))
    ].

tool_call(Tool, Arguments, ArgumentsError) ->
    Id0 = maps:get(id, Tool),
    CallId =
        case Id0 of
            <<>> ->
                <<"call_", (integer_to_binary(maps:get(index, Tool)))/binary>>;
            _ ->
                Id0
        end,
    pi_message:tool_call(
        CallId, maps:get(name, Tool), Arguments, ArgumentsError
    ).

starts_with(Bin, Prefix) ->
    byte_size(Bin) >= byte_size(Prefix) andalso
        binary_part(Bin, 0, byte_size(Prefix)) =:= Prefix.

tool_block(Tool) ->
    {Arguments, ArgumentsError} = pi_openai:parse_arguments(
        maps:get(args, Tool)
    ),
    {tool_call, tool_call(Tool, Arguments, ArgumentsError)}.
