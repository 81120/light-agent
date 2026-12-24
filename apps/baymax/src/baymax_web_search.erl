-module(baymax_web_search).

-export([format_response/1, create/1]).

-spec format_response(map() | term()) -> binary() | nil.
-spec create(binary()) -> pi_tool:tool().

-define(SEARCH_URL, <<"https://api.tavily.com/search">>).
-define(MAX_CONTENT_CHARS, 800).

format_response(Json) when is_map(Json) ->
    Answer =
        case maps:get(<<"answer">>, Json, nil) of
            Value when is_binary(Value) -> Value;
            _ -> nil
        end,
    Results =
        case maps:get(<<"results">>, Json, nil) of
            Items when is_list(Items) -> [I || I <- Items, is_map(I)];
            _ -> []
        end,
    Body = join(
        [format_result(Item, Index) || {Item, Index} <- index(Results)],
        <<"\n\n">>
    ),
    Text =
        case Answer of
            A when is_binary(A), A =/= <<>> ->
                <<"Answer: ", A/binary, "\n\n", Body/binary>>;
            _ ->
                Body
        end,
    case Text of
        <<>> -> <<"(no results)">>;
        _ -> Text
    end;
format_response(_Other) ->
    nil.

create(ApiKey) ->
    pi_tool:build(
        <<"web_search">>,
        <<"Search the web using the Tavily API. Returns an answer summary (when ",
            "available) and the top results with title, URL, and a content snippet. ",
            "Use this for current information beyond your training data.">>,
        pi_schema:obj(
            [
                {<<"query">>,
                    pi_schema:str([{description, <<"The search query">>}])},
                {<<"max_results">>,
                    pi_schema:int([
                        {description,
                            <<"Maximum number of results to return (default 5)">>}
                    ])}
            ],
            [{required, [<<"query">>]}]
        ),
        fun(Context) ->
            Args = maps:get(args, Context),
            case pi_signal:aborted(maps:get(signal, Context)) of
                true ->
                    pi_tool:text(<<"Operation aborted">>, [{is_error, true}]);
                false ->
                    Query = pi_tool_helpers:string_arg(Args, <<"query">>),
                    MaxResults = min(
                        10,
                        max(
                            1,
                            pi_tool_helpers:int_arg(Args, <<"max_results">>, 5)
                        )
                    ),
                    run_search(ApiKey, Query, MaxResults)
            end
        end,
        [{label, <<"Search the web">>}]
    ).

run_search(ApiKey, Query, MaxResults) ->
    try
        Payload =
            iolist_to_binary(
                json:encode(
                    #{
                        <<"query">> => Query,
                        <<"max_results">> => MaxResults,
                        <<"include_answer">> => true
                    }
                )
            ),
        case post_json(ApiKey, Payload) of
            {ok, Status, Body} when Status >= 200, Status < 300 ->
                handle_success(Status, Body, Query);
            {ok, Status, Body} ->
                pi_tool:text(
                    <<"Tavily search failed with HTTP ",
                        (integer_to_binary(Status))/binary, ": ",
                        (string:trim(Body))/binary>>,
                    [{is_error, true}]
                );
            {error, Reason} ->
                pi_tool:text(
                    format_term(Reason),
                    [{is_error, true}]
                )
        end
    catch
        error:Reason2 ->
            pi_tool:text(
                format_term(Reason2),
                [{is_error, true}]
            )
    end.

handle_success(Status, Body, Query) ->
    try json:decode(Body) of
        Json when is_map(Json) ->
            case format_response(Json) of
                Text when is_binary(Text) ->
                    pi_tool:text(
                        Text,
                        [
                            {details, #{
                                <<"query">> => Query,
                                <<"result_status">> => Status
                            }}
                        ]
                    );
                nil ->
                    pi_tool:text(
                        <<"Tavily returned an unexpected response format">>,
                        [{is_error, true}]
                    )
            end;
        _Other ->
            pi_tool:text(
                <<"Tavily returned an unexpected response format">>,
                [{is_error, true}]
            )
    catch
        _:_ ->
            pi_tool:text(
                <<"Tavily returned invalid JSON">>,
                [{is_error, true}]
            )
    end.

post_json(ApiKey, Payload) ->
    pi_openai:ensure_otp_paths(),
    {ok, _} = application:ensure_all_started(inets),
    {ok, _} = application:ensure_all_started(ssl),
    Url = binary_to_list(?SEARCH_URL),
    Headers =
        [
            {"authorization", "Bearer " ++ binary_to_list(ApiKey)},
            {"content-type", "application/json"}
        ],
    HttpOpts = [{timeout, 60000}, {autoredirect, false}],
    case
        httpc:request(
            post,
            {Url, Headers, "application/json", Payload},
            HttpOpts,
            [{body_format, binary}]
        )
    of
        {ok, {{_Version, Status, _Reason}, _RespHeaders, Body}} ->
            {ok, Status, Body};
        {error, Reason} ->
            {error, Reason}
    end.

format_result(Item, Index) ->
    Title = default(string_field(Item, <<"title">>), <<"(untitled)">>),
    Url = default(string_field(Item, <<"url">>), <<>>),
    Content0 = default(string_field(Item, <<"content">>), <<>>),
    Content =
        case string:length(Content0) > ?MAX_CONTENT_CHARS of
            true ->
                <<
                    (string:slice(Content0, 0, ?MAX_CONTENT_CHARS))/binary,
                    "..."
                >>;
            false ->
                Content0
        end,
    N = integer_to_binary(Index + 1),
    case Content of
        <<>> ->
            <<N/binary, ". ", Title/binary, "\n   ", Url/binary>>;
        _ ->
            <<N/binary, ". ", Title/binary, "\n   ", Url/binary, "\n   ",
                Content/binary>>
    end.

string_field(Item, Key) ->
    case maps:get(Key, Item, nil) of
        Value when is_binary(Value) -> Value;
        _ -> nil
    end.

default(nil, Default) -> Default;
default(Value, _Default) -> Value.

index(List) ->
    index(List, 0, []).

index([], _N, Acc) ->
    lists:reverse(Acc);
index([H | T], N, Acc) ->
    index(T, N + 1, [{H, N} | Acc]).

join([], _Sep) ->
    <<>>;
join([H | T], Sep) ->
    lists:foldl(fun(X, Acc) -> <<Acc/binary, Sep/binary, X/binary>> end, H, T).

format_term(Term) ->
    case unicode:characters_to_binary(io_lib:format("~p", [Term])) of
        Bin when is_binary(Bin) -> Bin;
        Error -> erlang:error({format_failed, Error})
    end.
