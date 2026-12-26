-module(baymax_session_store).

-export([default_dir/0, save/3, load/2, list/1, delete/2]).

-export_type([data/0]).

-type data() :: #{
    cwd => binary(),
    messages => [pi_message:message()],
    title => binary() | nil,
    mode => binary(),
    updated_at => binary(),
    updated_at_ms => integer(),
    session_id => binary()
}.

-spec default_dir() -> binary().
-spec save(false | binary() | string(), binary(), data()) ->
    ok | {error, term()}.
-spec load(false | binary() | string(), binary()) ->
    {ok, data()} | {error, not_found | term()}.
-spec list(false | binary() | string()) ->
    {ok, [data()]} | {error, term()}.
-spec delete(false | binary() | string(), binary()) ->
    ok | {error, term()}.

default_dir() ->
    case env_value("BAYMAX_SESSION_DIR") of
        nil -> filename:join(state_base(), <<"baymax/sessions">>);
        Dir -> Dir
    end.

save(false, _SessionId, _Data) ->
    ok;
save(Dir, SessionId, Data) ->
    case valid_session_id(SessionId) of
        false ->
            {error, invalid_session_id};
        true ->
            Path = session_path(Dir, SessionId),
            UpdatedMs = erlang:system_time(millisecond),
            Payload0 = #{
                <<"version">> => 1,
                <<"sessionId">> => SessionId,
                <<"cwd">> => maps:get(cwd, Data, <<>>),
                <<"updatedAt">> => iso8601(UpdatedMs),
                <<"updatedAtMs">> => UpdatedMs,
                <<"mode">> => maps:get(mode, Data, <<"ask">>),
                <<"messages">> => encode_messages(
                    maps:get(messages, Data, [])
                )
            },
            Payload =
                case maps:get(title, Data, nil) of
                    Title when is_binary(Title) ->
                        Payload0#{<<"title">> => Title};
                    _ ->
                        Payload0
                end,
            write_atomic(Path, acp_protocol:encode(Payload))
    end.

list(false) ->
    {ok, []};
list(Dir) ->
    case file:list_dir(dir_binary(Dir)) of
        {error, enoent} ->
            {ok, []};
        {error, Reason} ->
            {error, Reason};
        {ok, Names} ->
            Sessions = lists:filtermap(
                fun(Name) ->
                    BinName = name_binary(Name),
                    case filename:extension(BinName) of
                        <<".json">> ->
                            SessionId = filename:basename(
                                BinName, <<".json">>
                            ),
                            case load(Dir, SessionId) of
                                {ok, Data} ->
                                    {true, Data#{
                                        session_id => SessionId
                                    }};
                                _ ->
                                    false
                            end;
                        _ ->
                            false
                    end
                end,
                Names
            ),
            Sorted = lists:sort(
                fun(A, B) ->
                    maps:get(updated_at_ms, A, 0) >=
                        maps:get(updated_at_ms, B, 0)
                end,
                Sessions
            ),
            {ok, Sorted}
    end.

delete(false, _SessionId) ->
    ok;
delete(Dir, SessionId) ->
    case valid_session_id(SessionId) of
        false ->
            {error, invalid_session_id};
        true ->
            Path = session_path(Dir, SessionId),
            case file:delete(Path) of
                ok -> ok;
                {error, enoent} -> ok;
                {error, Reason} -> {error, Reason}
            end
    end.

load(false, _SessionId) ->
    {error, not_found};
load(Dir, SessionId) ->
    case valid_session_id(SessionId) of
        false ->
            {error, not_found};
        true ->
            Path = session_path(Dir, SessionId),
            case file:read_file(Path) of
                {error, enoent} ->
                    {error, not_found};
                {error, Reason} ->
                    {error, Reason};
                {ok, Bin} ->
                    load_binary(Bin, SessionId)
            end
    end.

load_binary(Bin, SessionId) ->
    try json:decode(Bin) of
        Payload when is_map(Payload) ->
            decode_session(Payload, SessionId);
        _ ->
            {error, invalid_session}
    catch
        _:_ -> {error, invalid_session}
    end.

decode_session(
    #{
        <<"version">> := 1,
        <<"sessionId">> := SessionId,
        <<"cwd">> := Cwd,
        <<"messages">> := RawMessages
    } = Payload,
    SessionId
) when is_binary(Cwd), is_list(RawMessages) ->
    case decode_messages(RawMessages, []) of
        {ok, Messages} ->
            UpdatedMs = decode_updated_ms(Payload),
            {ok, #{
                cwd => Cwd,
                messages => Messages,
                title => decode_title(maps:get(<<"title">>, Payload, nil)),
                mode => decode_mode(maps:get(<<"mode">>, Payload, nil)),
                updated_at => decode_updated_at(Payload, UpdatedMs),
                updated_at_ms => UpdatedMs
            }};
        error ->
            {error, invalid_session}
    end;
decode_session(_Payload, _SessionId) ->
    {error, invalid_session}.

encode_messages(Messages) ->
    [
        encode_message(Message)
     || Message <- Messages,
        is_map(Message),
        maps:get(type, Message, undefined) =/= system
    ].

encode_message(#{type := system, content := Content, timestamp := Timestamp}) ->
    #{
        <<"type">> => <<"system">>,
        <<"content">> => Content,
        <<"timestamp">> => Timestamp
    };
encode_message(#{
    type := user, content := Content, timestamp := Timestamp
}) ->
    #{
        <<"type">> => <<"user">>,
        <<"content">> => encode_parts(Content),
        <<"timestamp">> => Timestamp
    };
encode_message(#{
    type := assistant,
    content := Content,
    api := Api,
    provider := Provider,
    model := Model,
    usage := Usage,
    stop_reason := StopReason,
    error_message := ErrorMessage,
    timestamp := Timestamp
}) ->
    #{
        <<"type">> => <<"assistant">>,
        <<"content">> => encode_parts(Content),
        <<"api">> => Api,
        <<"provider">> => Provider,
        <<"model">> => Model,
        <<"usage">> => encode_usage(Usage),
        <<"stopReason">> => encode_stop_reason(StopReason),
        <<"errorMessage">> => ErrorMessage,
        <<"timestamp">> => Timestamp
    };
encode_message(#{
    type := tool_result,
    tool_call_id := ToolCallId,
    tool_name := ToolName,
    content := Content,
    details := Details,
    is_error := IsError,
    timestamp := Timestamp,
    duration_ms := DurationMs
}) ->
    #{
        <<"type">> => <<"tool_result">>,
        <<"toolCallId">> => ToolCallId,
        <<"toolName">> => ToolName,
        <<"content">> => encode_parts(Content),
        <<"details">> => Details,
        <<"isError">> => IsError,
        <<"timestamp">> => Timestamp,
        <<"durationMs">> => DurationMs
    };
encode_message(#{
    type := custom, kind := Kind, payload := Payload, timestamp := Timestamp
}) ->
    #{
        <<"type">> => <<"custom">>,
        <<"kind">> => Kind,
        <<"payload">> => Payload,
        <<"timestamp">> => Timestamp
    }.

encode_parts(Parts) ->
    [encode_part(Part) || Part <- Parts].

encode_part({text, Text}) ->
    #{<<"type">> => <<"text">>, <<"text">> => Text};
encode_part({thinking, Thinking, Signature}) ->
    #{
        <<"type">> => <<"thinking">>,
        <<"thinking">> => Thinking,
        <<"signature">> => Signature
    };
encode_part({image, Data, MimeType}) ->
    #{
        <<"type">> => <<"image">>,
        <<"data">> => base64:encode(Data),
        <<"mimeType">> => MimeType
    };
encode_part({audio, Data, MimeType}) ->
    #{
        <<"type">> => <<"audio">>,
        <<"data">> => base64:encode(Data),
        <<"mimeType">> => MimeType
    };
encode_part({tool_call, Call}) ->
    #{
        <<"type">> => <<"tool_call">>,
        <<"callId">> => maps:get(call_id, Call, <<>>),
        <<"name">> => maps:get(name, Call, <<>>),
        <<"arguments">> => maps:get(arguments, Call, #{}),
        <<"argumentsError">> => maps:get(arguments_error, Call, nil)
    }.

encode_usage(Usage) ->
    #{
        <<"inputTokens">> => maps:get(input_tokens, Usage, 0),
        <<"outputTokens">> => maps:get(output_tokens, Usage, 0),
        <<"cacheReadTokens">> => maps:get(cache_read_tokens, Usage, 0),
        <<"cacheWriteTokens">> => maps:get(cache_write_tokens, Usage, 0),
        <<"reasoningTokens">> => maps:get(reasoning_tokens, Usage, nil),
        <<"totalTokens">> => maps:get(total_tokens, Usage, 0),
        <<"costUsd">> => maps:get(cost_usd, Usage, 0.0)
    }.

encode_stop_reason(stop) -> <<"stop">>;
encode_stop_reason(tool_use) -> <<"tool_use">>;
encode_stop_reason(length) -> <<"length">>;
encode_stop_reason(error) -> <<"error">>;
encode_stop_reason(aborted) -> <<"aborted">>;
encode_stop_reason(pending) -> <<"pending">>.

decode_messages([], Acc) ->
    {ok, lists:reverse(Acc)};
decode_messages([Raw | Rest], Acc) ->
    case decode_message(Raw) of
        {ok, Message} -> decode_messages(Rest, [Message | Acc]);
        error -> error
    end;
decode_messages(_, _Acc) ->
    error.

decode_message(#{<<"type">> := <<"system">>, <<"content">> := Content} = R) when
    is_binary(Content)
->
    {ok, #{
        type => system,
        content => Content,
        timestamp => timestamp(R)
    }};
decode_message(#{<<"type">> := <<"user">>, <<"content">> := RawParts} = R) when
    is_list(RawParts)
->
    case decode_parts(RawParts) of
        {ok, Parts} ->
            {ok, #{
                type => user,
                content => Parts,
                timestamp => timestamp(R)
            }};
        error ->
            error
    end;
decode_message(
    #{<<"type">> := <<"assistant">>, <<"content">> := RawParts} = R
) when
    is_list(RawParts)
->
    case decode_parts(RawParts) of
        {ok, Parts} ->
            {ok, #{
                type => assistant,
                content => Parts,
                api => binary_or(maps:get(<<"api">>, R, nil), <<"unknown">>),
                provider => binary_or(
                    maps:get(<<"provider">>, R, nil), <<"unknown">>
                ),
                model => binary_or(
                    maps:get(<<"model">>, R, nil), <<"unknown">>
                ),
                usage => decode_usage(maps:get(<<"usage">>, R, nil)),
                stop_reason => decode_stop_reason(
                    maps:get(<<"stopReason">>, R, nil)
                ),
                error_message => nullable(
                    maps:get(<<"errorMessage">>, R, nil)
                ),
                timestamp => timestamp(R)
            }};
        error ->
            error
    end;
decode_message(
    #{<<"type">> := <<"tool_result">>, <<"content">> := RawParts} = R
) when is_list(RawParts) ->
    case decode_parts(RawParts) of
        {ok, Parts} ->
            {ok, #{
                type => tool_result,
                tool_call_id => binary_or(
                    maps:get(<<"toolCallId">>, R, nil), <<>>
                ),
                tool_name => binary_or(
                    maps:get(<<"toolName">>, R, nil), <<>>
                ),
                content => Parts,
                details => decode_details(maps:get(<<"details">>, R, nil)),
                is_error => truthy(maps:get(<<"isError">>, R, false)),
                timestamp => timestamp(R),
                duration_ms => nullable(
                    maps:get(<<"durationMs">>, R, nil)
                )
            }};
        error ->
            error
    end;
decode_message(#{<<"type">> := <<"custom">>, <<"kind">> := Kind} = R) when
    is_binary(Kind)
->
    {ok, #{
        type => custom,
        kind => Kind,
        payload => maps:get(<<"payload">>, R, null),
        timestamp => timestamp(R)
    }};
decode_message(_Raw) ->
    error.

decode_parts(Parts) ->
    decode_parts(Parts, []).

decode_parts([], Acc) ->
    {ok, lists:reverse(Acc)};
decode_parts([Raw | Rest], Acc) ->
    case decode_part(Raw) of
        {ok, Part} -> decode_parts(Rest, [Part | Acc]);
        error -> error
    end;
decode_parts(_, _Acc) ->
    error.

decode_part(#{<<"type">> := <<"text">>, <<"text">> := Text}) when
    is_binary(Text)
->
    {ok, {text, Text}};
decode_part(
    #{<<"type">> := <<"thinking">>, <<"thinking">> := Thinking} = R
) when
    is_binary(Thinking)
->
    {ok, {thinking, Thinking, nullable(maps:get(<<"signature">>, R, nil))}};
decode_part(#{<<"type">> := <<"image">>, <<"data">> := Data} = R) when
    is_binary(Data)
->
    try base64:decode(Data) of
        Decoded ->
            {ok, {
                image,
                Decoded,
                binary_or(maps:get(<<"mimeType">>, R, nil), <<>>)
            }}
    catch
        _:_ -> error
    end;
decode_part(#{<<"type">> := <<"audio">>, <<"data">> := Data} = R) when
    is_binary(Data)
->
    try base64:decode(Data) of
        Decoded ->
            {ok, {
                audio,
                Decoded,
                binary_or(maps:get(<<"mimeType">>, R, nil), <<>>)
            }}
    catch
        _:_ -> error
    end;
decode_part(#{<<"type">> := <<"tool_call">>} = R) ->
    {ok,
        {
            tool_call,
            #{
                call_id => binary_or(maps:get(<<"callId">>, R, nil), <<>>),
                name => binary_or(maps:get(<<"name">>, R, nil), <<>>),
                arguments => arguments_or_empty(
                    maps:get(<<"arguments">>, R, nil)
                ),
                arguments_error => nullable(
                    maps:get(<<"argumentsError">>, R, nil)
                )
            }
        }};
decode_part(_Raw) ->
    error.

decode_usage(Usage) when is_map(Usage) ->
    #{
        input_tokens => int_or(maps:get(<<"inputTokens">>, Usage, 0), 0),
        output_tokens => int_or(maps:get(<<"outputTokens">>, Usage, 0), 0),
        cache_read_tokens => int_or(
            maps:get(<<"cacheReadTokens">>, Usage, 0), 0
        ),
        cache_write_tokens => int_or(
            maps:get(<<"cacheWriteTokens">>, Usage, 0), 0
        ),
        reasoning_tokens => nullable(
            maps:get(<<"reasoningTokens">>, Usage, nil)
        ),
        total_tokens => int_or(maps:get(<<"totalTokens">>, Usage, 0), 0),
        cost_usd => float_or(maps:get(<<"costUsd">>, Usage, 0.0), 0.0)
    };
decode_usage(_) ->
    pi_usage:empty().

decode_stop_reason(<<"stop">>) -> stop;
decode_stop_reason(<<"tool_use">>) -> tool_use;
decode_stop_reason(<<"length">>) -> length;
decode_stop_reason(<<"error">>) -> error;
decode_stop_reason(<<"aborted">>) -> aborted;
decode_stop_reason(<<"pending">>) -> pending;
decode_stop_reason(_) -> stop.

decode_title(Title) when is_binary(Title), Title =/= <<>> -> Title;
decode_title(_) -> nil.

decode_mode(Mode) when is_binary(Mode), Mode =/= <<>> -> Mode;
decode_mode(_) -> <<"ask">>.

decode_updated_ms(#{<<"updatedAtMs">> := Ms}) when is_integer(Ms) ->
    Ms;
decode_updated_ms(_) ->
    0.

decode_updated_at(#{<<"updatedAt">> := At}, _UpdatedMs) when is_binary(At) ->
    At;
decode_updated_at(_Payload, UpdatedMs) ->
    iso8601(UpdatedMs).

iso8601(Ms) ->
    Seconds = Ms div 1000,
    unicode:characters_to_binary(
        calendar:system_time_to_rfc3339(Seconds, [
            {unit, second}, {offset, "Z"}
        ])
    ).

dir_binary(Dir) when is_binary(Dir) -> Dir;
dir_binary(Dir) -> list_to_binary(Dir).

name_binary(Name) when is_binary(Name) -> Name;
name_binary(Name) -> list_to_binary(Name).

session_path(Dir, SessionId) ->
    filename:join(
        dir_binary(Dir),
        <<SessionId/binary, ".json">>
    ).

valid_session_id(SessionId) when
    is_binary(SessionId),
    byte_size(SessionId) > 0,
    byte_size(SessionId) =< 128
->
    lists:all(fun safe_session_char/1, binary_to_list(SessionId));
valid_session_id(_) ->
    false.

safe_session_char(C) when C >= $a, C =< $z -> true;
safe_session_char(C) when C >= $A, C =< $Z -> true;
safe_session_char(C) when C >= $0, C =< $9 -> true;
safe_session_char($_) -> true;
safe_session_char($-) -> true;
safe_session_char(_) -> false.

write_atomic(Path, Bin) ->
    _ = filelib:ensure_dir(Path),
    Tmp = <<
        Path/binary,
        ".",
        (integer_to_binary(erlang:unique_integer([positive])))/binary,
        ".tmp"
    >>,
    case file:write_file(Tmp, Bin) of
        ok ->
            case file:rename(Tmp, Path) of
                ok ->
                    ok;
                {error, Reason} ->
                    _ = file:delete(Tmp),
                    {error, Reason}
            end;
        {error, Reason} ->
            _ = file:delete(Tmp),
            {error, Reason}
    end.

state_base() ->
    case env_value("XDG_STATE_HOME") of
        nil -> filename:join(home_dir(), <<".local/state">>);
        Dir -> Dir
    end.

home_dir() ->
    case env_value("HOME") of
        nil -> <<".">>;
        Dir -> Dir
    end.

env_value(Name) ->
    case os:getenv(Name) of
        false -> nil;
        "" -> nil;
        Value -> unicode:characters_to_binary(Value)
    end.

timestamp(Map) ->
    case maps:get(<<"timestamp">>, Map, 0.0) of
        Value when is_integer(Value); is_float(Value) -> Value;
        _ -> 0.0
    end.

nullable(null) -> nil;
nullable(Value) -> Value.

decode_details(Value) ->
    normalize_nulls(Value).

normalize_nulls(null) ->
    nil;
normalize_nulls(Map) when is_map(Map) ->
    maps:map(fun(_Key, Val) -> normalize_nulls(Val) end, Map);
normalize_nulls(List) when is_list(List) ->
    [normalize_nulls(Item) || Item <- List];
normalize_nulls(Value) ->
    Value.

truthy(true) -> true;
truthy(_) -> false.

binary_or(Value, _Default) when is_binary(Value) -> Value;
binary_or(_Value, Default) -> Default.

int_or(Value, _Default) when is_integer(Value) -> Value;
int_or(_Value, Default) -> Default.

float_or(Value, _Default) when is_float(Value) -> Value;
float_or(Value, _Default) when is_integer(Value) -> Value * 1.0;
float_or(_Value, Default) -> Default.

arguments_or_empty(Value) when is_map(Value) -> Value;
arguments_or_empty(_Value) -> #{}.
