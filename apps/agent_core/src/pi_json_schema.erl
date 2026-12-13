-module(pi_json_schema).

-export([validate_arguments/2]).

-spec validate_arguments(pi_tool:tool(), map() | term()) ->
    ok | {error, binary()}.

validate_arguments(Tool, Args) when is_map(Args) ->
    Schema = maps:get(parameters, Tool),
    case validate(Schema, Args, <<"$">>) of
        [] -> ok;
        Errors -> {error, join(Errors, <<"; ">>)}
    end;
validate_arguments(_Tool, _Args) ->
    {error, <<"tool arguments must be a JSON object">>}.

validate(Schema, Value, Path) when is_map(Schema) ->
    E0 = [],
    E1 = prepend_type(E0, maps:get(<<"type">>, Schema, undefined), Value, Path),
    E2 = prepend_enum(E1, maps:get(<<"enum">>, Schema, undefined), Value, Path),
    E3 = prepend_const(
        E2, maps:get(<<"const">>, Schema, undefined), Value, Path
    ),
    E4 = prepend_minimum(
        E3, maps:get(<<"minimum">>, Schema, undefined), Value, Path
    ),
    E5 = prepend_maximum(
        E4, maps:get(<<"maximum">>, Schema, undefined), Value, Path
    ),
    E6 = prepend_min_length(
        E5, maps:get(<<"minLength">>, Schema, undefined), Value, Path
    ),
    E7 = prepend_max_length(
        E6, maps:get(<<"maxLength">>, Schema, undefined), Value, Path
    ),
    E8 = prepend_properties(
        E7, maps:get(<<"properties">>, Schema, undefined), Value, Path, Schema
    ),
    E9 = prepend_items(
        E8, maps:get(<<"items">>, Schema, undefined), Value, Path
    ),
    E10 = prepend_all_of(
        E9, maps:get(<<"allOf">>, Schema, undefined), Value, Path
    ),
    E11 = prepend_any_of(
        E10, maps:get(<<"anyOf">>, Schema, undefined), Value, Path
    ),
    lists:reverse(E11);
validate(_Schema, _Value, _Path) ->
    [].

prepend_type(Errors, undefined, _Value, _Path) ->
    Errors;
prepend_type(Errors, Expected, Value, Path) ->
    case validate_type(Path, Expected, Value) of
        [] -> Errors;
        New -> New ++ Errors
    end.

validate_type(Path, Expected, Value) ->
    RawTypes =
        case true of
            _ when is_binary(Expected) -> [Expected];
            _ when is_list(Expected) -> [T || T <- Expected, is_binary(T)];
            _ -> []
        end,
    ExpectedTypes = [T || T <- RawTypes, T =/= <<"null">>],
    ValueIsNull = Value =:= nil,
    NullIsAllowed = lists:member(<<"null">>, RawTypes),
    case true of
        _ when ValueIsNull andalso NullIsAllowed ->
            [];
        _ when ExpectedTypes =:= [] ->
            [];
        _ ->
            case
                lists:any(fun(T) -> type_matches(T, Value) end, ExpectedTypes)
            of
                true ->
                    [];
                false ->
                    [
                        <<Path/binary, ": expected ",
                            (join(ExpectedTypes, <<" or ">>))/binary>>
                    ]
            end
    end.

type_matches(<<"object">>, Value) ->
    is_map(Value);
type_matches(<<"array">>, Value) ->
    is_list(Value);
type_matches(<<"string">>, Value) ->
    is_binary(Value);
type_matches(<<"number">>, Value) ->
    is_number(Value);
type_matches(<<"integer">>, Value) when is_integer(Value) -> true;
type_matches(<<"integer">>, Value) when is_float(Value) ->
    Value == trunc(Value);
type_matches(<<"integer">>, _Value) ->
    false;
type_matches(<<"boolean">>, Value) ->
    is_boolean(Value);
type_matches(<<"null">>, Value) ->
    Value =:= nil;
type_matches(_Expected, _Value) ->
    true.

prepend_enum(Errors, undefined, _Value, _Path) ->
    Errors;
prepend_enum(Errors, Allowed, Value, Path) ->
    case
        is_list(Allowed) andalso
            not lists:any(fun(A) -> A == Value end, Allowed)
    of
        true ->
            [
                <<Path/binary, ": value is not one of the allowed values">>
                | Errors
            ];
        false ->
            Errors
    end.

prepend_const(Errors, undefined, _Value, _Path) ->
    Errors;
prepend_const(Errors, Expected, Value, Path) ->
    case Expected == Value of
        true -> Errors;
        false -> [<<Path/binary, ": value does not match const">> | Errors]
    end.

prepend_minimum(Errors, undefined, _Value, _Path) ->
    Errors;
prepend_minimum(Errors, Min, Value, Path) ->
    case true of
        _ when is_integer(Min) andalso is_integer(Value) andalso Value < Min ->
            [
                <<Path/binary, ": must be >= ",
                    (integer_to_binary(Min))/binary>>
                | Errors
            ];
        _ when is_float(Min) andalso is_integer(Value) andalso Value < Min ->
            [<<Path/binary, ": must be >= ", (format_g(Min))/binary>> | Errors];
        _ when is_float(Min) andalso is_float(Value) andalso Value < Min ->
            [<<Path/binary, ": must be >= ", (format_g(Min))/binary>> | Errors];
        _ ->
            Errors
    end.

prepend_maximum(Errors, undefined, _Value, _Path) ->
    Errors;
prepend_maximum(Errors, Max, Value, Path) ->
    case true of
        _ when is_integer(Max) andalso is_integer(Value) andalso Value > Max ->
            [
                <<Path/binary, ": must be <= ",
                    (integer_to_binary(Max))/binary>>
                | Errors
            ];
        _ when is_float(Max) andalso is_integer(Value) andalso Value > Max ->
            [<<Path/binary, ": must be <= ", (format_g(Max))/binary>> | Errors];
        _ when is_float(Max) andalso is_float(Value) andalso Value > Max ->
            [<<Path/binary, ": must be <= ", (format_g(Max))/binary>> | Errors];
        _ ->
            Errors
    end.

prepend_min_length(Errors, undefined, _Value, _Path) ->
    Errors;
prepend_min_length(Errors, Min, Value, Path) ->
    case
        is_integer(Min) andalso is_binary(Value) andalso
            string:length(Value) < Min
    of
        true ->
            [
                <<Path/binary, ": must have at least ",
                    (integer_to_binary(Min))/binary, " characters">>
                | Errors
            ];
        false ->
            Errors
    end.

prepend_max_length(Errors, undefined, _Value, _Path) ->
    Errors;
prepend_max_length(Errors, Max, Value, Path) ->
    case
        is_integer(Max) andalso is_binary(Value) andalso
            string:length(Value) > Max
    of
        true ->
            [
                <<Path/binary, ": must have at most ",
                    (integer_to_binary(Max))/binary, " characters">>
                | Errors
            ];
        false ->
            Errors
    end.

prepend_properties(Errors, undefined, _Value, _Path, _Schema) ->
    Errors;
prepend_properties(Errors, Schemas, Value, Path, Schema) ->
    case is_map(Schemas) andalso is_map(Value) of
        false ->
            Errors;
        true ->
            E1 =
                maps:fold(
                    fun(Key, V, Acc) ->
                        case maps:find(Key, Schemas) of
                            {ok, S} ->
                                validate(S, V, <<Path/binary, ".", Key/binary>>) ++
                                    Acc;
                            error ->
                                Acc
                        end
                    end,
                    Errors,
                    Value
                ),
            E2 =
                case maps:get(<<"required">>, Schema, undefined) of
                    Reqs when is_list(Reqs) ->
                        lists:foldl(
                            fun(Key, Acc) ->
                                case
                                    is_binary(Key) andalso
                                        not maps:is_key(Key, Value)
                                of
                                    true ->
                                        [
                                            <<Path/binary,
                                                ": missing required property ",
                                                (inspect_bin(Key))/binary>>
                                            | Acc
                                        ];
                                    false ->
                                        Acc
                                end
                            end,
                            E1,
                            Reqs
                        );
                    _ ->
                        E1
                end,
            case maps:get(<<"additionalProperties">>, Schema, undefined) of
                false ->
                    maps:fold(
                        fun(Key, _V, Acc) ->
                            case maps:is_key(Key, Schemas) of
                                true ->
                                    Acc;
                                false ->
                                    [
                                        <<Path/binary, ": unexpected property ",
                                            (inspect_bin(Key))/binary>>
                                        | Acc
                                    ]
                            end
                        end,
                        E2,
                        Value
                    );
                _ ->
                    E2
            end
    end.

prepend_items(Errors, undefined, _Value, _Path) ->
    Errors;
prepend_items(Errors, ItemSchema, Value, Path) ->
    case is_list(Value) of
        false ->
            Errors;
        true ->
            New =
                flat_map_indexed(
                    fun(Index, V) ->
                        validate(
                            ItemSchema,
                            V,
                            <<Path/binary, "[",
                                (integer_to_binary(Index))/binary, "]">>
                        )
                    end,
                    Value
                ),
            New ++ Errors
    end.

prepend_all_of(Errors, undefined, _Value, _Path) ->
    Errors;
prepend_all_of(Errors, Schemas, Value, Path) ->
    case is_list(Schemas) of
        false ->
            Errors;
        true ->
            lists:append([validate(S, Value, Path) || S <- Schemas]) ++ Errors
    end.

prepend_any_of(Errors, undefined, _Value, _Path) ->
    Errors;
prepend_any_of(Errors, Schemas, Value, Path) ->
    case
        is_list(Schemas) andalso
            not lists:any(
                fun(S) -> validate(S, Value, Path) =:= [] end, Schemas
            )
    of
        true -> [<<Path/binary, ": does not match anyOf">> | Errors];
        false -> Errors
    end.

flat_map_indexed(Fun, List) ->
    flat_map_indexed(Fun, List, 0, []).

flat_map_indexed(_Fun, [], _Index, Acc) ->
    lists:reverse(Acc);
flat_map_indexed(Fun, [H | T], Index, Acc) ->
    flat_map_indexed(Fun, T, Index + 1, lists:reverse(Fun(Index, H)) ++ Acc).

inspect_bin(Bin) ->
    <<"\"", Bin/binary, "\"">>.

join([], _Sep) ->
    <<>>;
join([H | T], Sep) ->
    lists:foldl(fun(X, Acc) -> <<Acc/binary, Sep/binary, X/binary>> end, H, T).

format_g(F) ->
    case F == trunc(F) andalso abs(F) < 1.0e15 of
        true -> integer_to_binary(trunc(F));
        false -> float_to_binary(F, [short])
    end.
