-module(pi_openai).

-export([
    create/0, create/1,
    message_to_openai/1,
    tool_call_to_openai/1,
    tool_to_openai/1,
    usage_of_json/1,
    chat_completions_url/1,
    parse_arguments/1,
    error_message/3,
    ensure_otp_paths/0
]).

-export_type([provider/0]).

-type provider() :: fun(
    (
        pi_model:model(),
        pi_llm_context:context(),
        map(),
        fun((term()) -> any())
    ) -> pi_message:message()
).

-spec create() -> provider().
-spec create([{atom(), term()}]) -> provider().
-spec message_to_openai(pi_message:message()) -> map().
-spec tool_call_to_openai(pi_message:tool_call()) -> map().
-spec tool_to_openai(pi_tool:tool()) -> map().
-spec usage_of_json(map() | term()) -> pi_usage:usage().
-spec chat_completions_url(binary()) -> binary().
-spec parse_arguments(binary()) -> {map(), binary() | nil}.
-spec error_message(pi_model:model(), error | aborted, binary()) ->
    pi_message:message().
-spec ensure_otp_paths() -> ok.

create() ->
    create([]).

create(Opts) ->
    BaseUrl = opt(base_url, Opts, <<"https://api.openai.com/v1">>),
    ApiKey =
        case opt(api_key, Opts, undefined) of
            undefined -> env(<<"OPENAI_API_KEY">>);
            ApiKeyValue -> ApiKeyValue
        end,
    fun(Model, Context, Options, Emit) ->
        Key = or_else(maps:get(api_key, Options), ApiKey),
        case Key of
            nil ->
                Message = error_message(Model, error, missing_key_message()),
                Emit({assistant_error, error, Message}),
                Message;
            _ ->
                case signal_aborted(maps:get(signal, Options, nil)) of
                    true ->
                        Message = error_message(
                            Model, aborted, <<"Operation aborted">>
                        ),
                        Emit({assistant_error, aborted, Message}),
                        Message;
                    false ->
                        Base =
                            case maps:get(base_url, Model) of
                                <<>> -> BaseUrl;
                                ModelBase -> ModelBase
                            end,
                        Url = chat_completions_url(Base),
                        Payload = iolist_to_binary(
                            json:encode(build_payload(Model, Context, Options))
                        ),
                        Signal =
                            case maps:get(signal, Options, nil) of
                                nil -> pi_signal:create();
                                S -> S
                            end,
                        stream_http(Model, Url, Key, Payload, Signal, Emit)
                end
        end
    end.

message_to_openai(Message) ->
    case maps:get(type, Message, undefined) of
        system ->
            #{
                <<"role">> => <<"system">>,
                <<"content">> => maps:get(content, Message)
            };
        user ->
            #{
                <<"role">> => <<"user">>,
                <<"content">> => user_content(maps:get(content, Message))
            };
        assistant ->
            assistant_to_openai(Message);
        tool_result ->
            #{
                <<"role">> => <<"tool">>,
                <<"tool_call_id">> => maps:get(tool_call_id, Message),
                <<"content">> => parts_text(maps:get(content, Message))
            };
        custom ->
            #{
                <<"role">> => <<"user">>,
                <<"content">> => pi_message:text(Message)
            }
    end.

tool_call_to_openai(Call) ->
    #{
        <<"id">> => maps:get(call_id, Call),
        <<"type">> => <<"function">>,
        <<"function">> =>
            #{
                <<"name">> => maps:get(name, Call),
                <<"arguments">> => iolist_to_binary(
                    json:encode(maps:get(arguments, Call))
                )
            }
    }.

tool_to_openai(Tool) ->
    #{
        <<"type">> => <<"function">>,
        <<"function">> =>
            #{
                <<"name">> => maps:get(name, Tool),
                <<"description">> => maps:get(description, Tool),
                <<"parameters">> => maps:get(parameters, Tool)
            }
    }.

usage_of_json(Json) when is_map(Json) ->
    Input = json_int(Json, <<"prompt_tokens">>),
    Output = json_int(Json, <<"completion_tokens">>),
    Total =
        case json_int(Json, <<"total_tokens">>) of
            0 -> Input + Output;
            T -> T
        end,
    CacheRead =
        case maps:get(<<"prompt_tokens_details">>, Json, nil) of
            Details when is_map(Details) ->
                json_int(Details, <<"cached_tokens">>);
            _ ->
                0
        end,
    Reasoning =
        case maps:get(<<"completion_tokens_details">>, Json, nil) of
            Details2 when is_map(Details2) ->
                case maps:get(<<"reasoning_tokens">>, Details2, nil) of
                    Value when is_integer(Value) -> Value;
                    _ -> nil
                end;
            _ ->
                nil
        end,
    Base = pi_usage:empty(),
    Base#{
        input_tokens := Input,
        output_tokens := Output,
        cache_read_tokens := CacheRead,
        reasoning_tokens := Reasoning,
        total_tokens := Total
    };
usage_of_json(_Other) ->
    pi_usage:empty().

chat_completions_url(Base) ->
    Base1 = strip_trailing_slash(Base),
    case ends_with(Base1, <<"/chat/completions">>) of
        true -> Base1;
        false -> <<Base1/binary, "/chat/completions">>
    end.

parse_arguments(<<>>) ->
    {#{}, nil};
parse_arguments(Text) ->
    try json:decode(Text) of
        Json when is_map(Json) ->
            {Json, nil};
        _Other ->
            {#{}, <<"tool arguments were not a JSON object">>}
    catch
        _:_ ->
            {#{}, <<"invalid tool arguments JSON">>}
    end.

error_message(Model, Reason, Message) ->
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

missing_key_message() ->
    <<"Missing API key. Set API_KEY (or OPENAI_API_KEY) in the environment ",
        "or .env file, or pass api_key to the provider.">>.

build_payload(Model, Context, Options) ->
    Messages = [message_to_openai(M) || M <- maps:get(messages, Context)],
    Json0 =
        #{
            <<"model">> => maps:get(model_id, Model),
            <<"messages">> => Messages,
            <<"stream">> => true,
            <<"stream_options">> => #{<<"include_usage">> => true}
        },
    Tools = maps:get(tools, Context),
    Json1 =
        case Tools of
            [] -> Json0;
            _ -> Json0#{<<"tools">> => [tool_to_openai(T) || T <- Tools]}
        end,
    Json2 =
        case maps:get(temperature, Options, nil) of
            nil -> Json1;
            Temperature -> Json1#{<<"temperature">> => Temperature}
        end,
    case maps:get(max_tokens_override, Options, nil) of
        nil -> Json2;
        Tokens -> Json2#{<<"max_tokens">> => Tokens}
    end.

stream_http(Model, Url, Key, Payload, Signal, Emit) ->
    try
        ensure_otp_paths(),
        {ok, _} = application:ensure_all_started(inets),
        Uri = binary_to_list(Url),
        _ =
            case Uri of
                "https" ++ _ -> application:ensure_all_started(ssl);
                _ -> ok
            end,
        Headers =
            [
                {"authorization", "Bearer " ++ binary_to_list(Key)},
                {"content-type", "application/json"},
                {"accept", "text/event-stream"}
            ],
        HttpOpts =
            [
                {timeout, 600000},
                {connect_timeout, 15000},
                {autoredirect, false}
            ],
        ReqOpts = [{sync, false}, {stream, self}, {body_format, binary}],
        case
            httpc:request(
                post,
                {Uri, Headers, "application/json", Payload},
                HttpOpts,
                ReqOpts
            )
        of
            {ok, ReqId} ->
                collect_http(
                    ReqId,
                    pi_openai_stream:new(Model),
                    Model,
                    Signal,
                    Emit,
                    <<>>,
                    false
                );
            {error, Reason} ->
                erlang:error({http_error, Reason})
        end
    catch
        error:Reason2 ->
            Reason3 =
                case pi_signal:aborted(Signal) of
                    true -> aborted;
                    false -> error
                end,
            Message = error_message(Model, Reason3, exception_message(Reason2)),
            Emit({assistant_error, Reason3, Message}),
            Message
    end.

collect_http(ReqId, Stream, Model, Signal, Emit, Raw, SawData) ->
    receive
        {http, {ReqId, stream_start, _Headers}} ->
            collect_http(ReqId, Stream, Model, Signal, Emit, Raw, SawData);
        {http, {ReqId, stream, Data}} ->
            case pi_signal:aborted(Signal) of
                true ->
                    httpc:cancel_request(ReqId),
                    pi_openai_stream:finish(Stream, Signal, Emit);
                false ->
                    Stream1 = pi_openai_stream:chunk(Stream, Data, Emit),
                    collect_http(
                        ReqId,
                        Stream1,
                        Model,
                        Signal,
                        Emit,
                        <<Raw/binary, Data/binary>>,
                        SawData orelse saw_data(Data)
                    )
            end;
        {http, {ReqId, stream_end, _Headers}} ->
            case SawData orelse pi_signal:aborted(Signal) of
                true ->
                    pi_openai_stream:finish(Stream, Signal, Emit);
                false ->
                    Message =
                        error_message(
                            Model,
                            error,
                            <<"Provider returned an invalid streaming response: ",
                                (string:trim(Raw))/binary>>
                        ),
                    Emit({assistant_error, error, Message}),
                    Message
            end;
        {http, {ReqId, {{_Version, Status, _Reason}, _Headers, Body}}} when
            is_integer(Status)
        ->
            handle_http_response(Status, Body, Stream, Model, Signal, Emit);
        {http, {ReqId, {error, Reason}}} ->
            erlang:error({http_error, Reason})
    after 600000 ->
        httpc:cancel_request(ReqId),
        erlang:error(timeout)
    end.

handle_http_response(Status, Body, Stream, Model, Signal, Emit) ->
    case Status >= 200 andalso Status < 300 of
        true ->
            case saw_data(Body) of
                true ->
                    Stream1 = pi_openai_stream:chunk(Stream, Body, Emit),
                    pi_openai_stream:finish(Stream1, Signal, Emit);
                false ->
                    fail_stream(
                        Model,
                        <<"Provider returned an invalid streaming response: ",
                            (truncate_body(Body))/binary>>,
                        Emit
                    )
            end;
        false ->
            fail_stream(
                Model,
                <<"HTTP ", (integer_to_binary(Status))/binary, ": ",
                    (truncate_body(Body))/binary>>,
                Emit
            )
    end.

fail_stream(Model, Text, Emit) ->
    Message = error_message(Model, error, Text),
    Emit({assistant_error, error, Message}),
    Message.

truncate_body(Body) when is_binary(Body) ->
    Trimmed = string:trim(Body),
    case byte_size(Trimmed) > 1000 of
        true -> binary_part(Trimmed, 0, 1000);
        false -> Trimmed
    end;
truncate_body(Body) ->
    iolist_to_binary(io_lib:format("~p", [Body])).

saw_data(Data) ->
    binary:match(Data, <<"data:">>) =/= nomatch.

assistant_to_openai(Message) ->
    Text = pi_message:text(Message),
    Calls = pi_message:tool_calls(maps:get(content, Message)),
    Json =
        #{
            <<"role">> => <<"assistant">>,
            <<"content">> =>
                case Text of
                    <<>> -> null;
                    _ -> Text
                end
        },
    case Calls of
        [] -> Json;
        _ -> Json#{<<"tool_calls">> => [tool_call_to_openai(C) || C <- Calls]}
    end.

parts_text(Parts) ->
    iolist_to_binary([Text || {text, Text} <- Parts]).

user_content(Parts) ->
    case
        lists:all(
            fun
                ({text, _}) -> true;
                (_) -> false
            end,
            Parts
        )
    of
        true -> parts_text(Parts);
        false -> [part_to_openai(P) || P <- Parts]
    end.

part_to_openai({text, Text}) ->
    #{<<"type">> => <<"text">>, <<"text">> => Text};
part_to_openai({image, Data, MimeType}) ->
    #{
        <<"type">> => <<"image_url">>,
        <<"image_url">> => #{
            <<"url">> => <<
                "data:",
                MimeType/binary,
                ";base64,",
                (base64:encode(Data))/binary
            >>
        }
    };
part_to_openai({audio, Data, MimeType}) ->
    #{
        <<"type">> => <<"input_audio">>,
        <<"input_audio">> => #{
            <<"data">> => base64:encode(Data),
            <<"format">> => audio_format(MimeType)
        }
    }.

audio_format(MimeType) ->
    case binary:split(MimeType, <<"/">>) of
        [_Type, Subtype] ->
            case Subtype of
                <<"mpeg">> -> <<"mp3">>;
                <<"mp3">> -> <<"mp3">>;
                <<"wav">> -> <<"wav">>;
                <<"x-wav">> -> <<"wav">>;
                Other -> Other
            end;
        _ ->
            <<"wav">>
    end.

json_int(Json, Key) ->
    case maps:get(Key, Json, nil) of
        Value when is_integer(Value) -> Value;
        _ -> 0
    end.

strip_trailing_slash(Bin) ->
    Size = byte_size(Bin),
    case Size > 0 of
        true ->
            case binary_part(Bin, Size - 1, 1) of
                <<"/">> -> binary_part(Bin, 0, Size - 1);
                _ -> Bin
            end;
        false ->
            Bin
    end.

ends_with(Bin, Suffix) ->
    BinSize = byte_size(Bin),
    SuffixSize = byte_size(Suffix),
    BinSize >= SuffixSize andalso
        binary_part(Bin, BinSize - SuffixSize, SuffixSize) =:= Suffix.

exception_message(#{message := M}) when is_binary(M) ->
    M;
exception_message(Reason) ->
    format_term(Reason).

format_term(Term) ->
    unicode:characters_to_binary(io_lib:format("~p", [Term])).

opt(Key, Opts, Default) ->
    case lists:keyfind(Key, 1, Opts) of
        {Key, Value} -> Value;
        false -> Default
    end.

env(Name) ->
    case os:getenv(binary_to_list(Name)) of
        false -> nil;
        "" -> nil;
        Value -> list_to_binary(Value)
    end.

or_else(nil, Other) -> Other;
or_else(undefined, Other) -> Other;
or_else(Value, _Other) -> Value.

signal_aborted(nil) -> false;
signal_aborted(undefined) -> false;
signal_aborted(Signal) -> pi_signal:aborted(Signal).

ensure_otp_paths() ->
    Root = code:root_dir(),
    Dirs = filelib:wildcard(filename:join([Root, "lib", "*", "ebin"])),
    lists:foreach(fun code:add_pathz/1, Dirs),
    ok.
