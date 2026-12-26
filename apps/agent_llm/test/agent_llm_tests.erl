-module(agent_llm_tests).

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

collect_events() ->
    receive
        {sse_event, Event} -> [Event | collect_events()]
    after 0 -> []
    end.

dotenv_parsing_test() ->
    Content = iolist_to_binary(
        [
            "# comment line\n",
            "API_KEY=abc123\n",
            "BASE_URL = https://example.com/v1/chat/completions \n",
            "MODEL=\"glm-4.7-flash\"\n",
            "export TOKEN='quoted'\n",
            "EMPTY=\n",
            "not_a_pair"
        ]
    ),
    Values = pi_dotenv:parse(Content),
    Find = fun(Name) -> lists:keyfind(Name, 1, Values) end,
    ?assertEqual({<<"API_KEY">>, <<"abc123">>}, Find(<<"API_KEY">>)),
    ?assertEqual(
        {<<"BASE_URL">>, <<"https://example.com/v1/chat/completions">>},
        Find(<<"BASE_URL">>)
    ),
    ?assertEqual({<<"MODEL">>, <<"glm-4.7-flash">>}, Find(<<"MODEL">>)),
    ?assertEqual({<<"TOKEN">>, <<"quoted">>}, Find(<<"TOKEN">>)),
    ?assertEqual({<<"EMPTY">>, <<>>}, Find(<<"EMPTY">>)),
    ?assertEqual(false, Find(<<"not_a_pair">>)),
    ?assertEqual([], pi_dotenv:load([{path, <<"/nonexistent/.env">>}])).

sse_buffering_test() ->
    {Lines0, Sse0} = pi_sse:feed(pi_sse:new(), <<"data: hel">>),
    ?assertEqual([], Lines0),
    {Lines1, Sse1} = pi_sse:feed(Sse0, <<"lo\n\ndata: ">>),
    ?assertEqual([<<"data: hello">>, <<>>], Lines1),
    {Lines2, Sse2} = pi_sse:feed(Sse1, <<"done\n">>),
    ?assertEqual([<<"data: done">>], Lines2),
    ?assertEqual(<<>>, maps:get(remainder, Sse2)).

sse_parsing_test() ->
    Sse = iolist_to_binary(
        [
            "data: {\"choices\":[{\"delta\":{\"role\":\"assistant\"}}]}\n\n",
            "data: {\"choices\":[{\"delta\":{\"content\":\"Hel\"}}]}\n\n",
            "data: {\"choices\":[{\"delta\":{\"content\":\"lo\"}}]}\n\n",
            "data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"call_1\",",
            "\"type\":\"function\",\"function\":{\"name\":\"echo\",\"arguments\":\"{\\\"text\\\":\"}}]}}]}\n\n",
            "data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,",
            "\"function\":{\"arguments\":\"\\\"hi\\\"}\"}}]}}]}\n\n",
            "data: {\"choices\":[{\"delta\":{},\"finish_reason\":\"tool_calls\"}]}\n\n",
            "data: {\"choices\":[],\"usage\":{\"prompt_tokens\":10,\"completion_tokens\":5,\"total_tokens\":15}}\n\n",
            "data: [DONE]\n"
        ]
    ),
    Split = byte_size(Sse) div 2,
    Left = binary_part(Sse, 0, Split),
    Right = binary_part(Sse, Split, byte_size(Sse) - Split),
    Self = self(),
    Emit = fun(Event) -> Self ! {sse_event, Event} end,
    Stream0 = pi_openai_stream:new(model()),
    Stream1 = pi_openai_stream:chunk(Stream0, Left, Emit),
    Stream2 = pi_openai_stream:chunk(Stream1, Right, Emit),
    Final = pi_openai_stream:finish(Stream2, pi_signal:create(), Emit),
    Deltas = iolist_to_binary([D || {text_delta, _I, D, _P} <- collect_events()]),
    ?assertEqual(<<"Hello">>, Deltas),
    ?assertEqual(<<"Hello">>, pi_message:text(Final)),
    ?assertEqual(tool_use, maps:get(stop_reason, Final)),
    ?assertEqual(10, maps:get(input_tokens, maps:get(usage, Final))),
    ?assertEqual(5, maps:get(output_tokens, maps:get(usage, Final))),
    ?assertEqual(15, maps:get(total_tokens, maps:get(usage, Final))),
    #{content := Content0} = Final,
    Content =
        case Content0 of
            ContentList when is_list(ContentList) -> ContentList;
            _ -> erlang:error({unexpected_content, Final})
        end,
    [Call] = pi_message:tool_calls(Content),
    ?assertEqual(<<"echo">>, maps:get(name, Call)),
    ?assertEqual(
        <<"{\"text\":\"hi\"}">>,
        iolist_to_binary(json:encode(maps:get(arguments, Call)))
    ).

http_streaming_test() ->
    {ok, Listen} = gen_tcp:listen(0, [
        binary, {packet, raw}, {active, false}, {reuseaddr, true}
    ]),
    {ok, Port} = inet:port(Listen),
    Sse = iolist_to_binary(
        [
            "data: {\"choices\":[{\"delta\":{\"content\":\"Hel\"}}]}\n\n",
            "data: {\"choices\":[{\"delta\":{\"content\":\"lo\"}}]}\n\n",
            "data: {\"choices\":[{\"delta\":{},\"finish_reason\":\"stop\"}]}\n\n",
            "data: {\"choices\":[],\"usage\":{\"prompt_tokens\":3,\"completion_tokens\":2,\"total_tokens\":5}}\n\n",
            "data: [DONE]\n"
        ]
    ),
    _Server = spawn(fun() ->
        case gen_tcp:accept(Listen, 5000) of
            {ok, Socket} ->
                Header =
                    <<"HTTP/1.1 200 OK\r\ncontent-type: text/event-stream\r\ncontent-length: ",
                        (integer_to_binary(byte_size(Sse)))/binary,
                        "\r\n\r\n">>,
                gen_tcp:send(Socket, <<Header/binary, Sse/binary>>),
                gen_tcp:close(Socket);
            {error, _} ->
                ok
        end
    end),
    Model = (model())#{
        base_url =>
            <<"http://localhost:", (integer_to_binary(Port))/binary, "/v1">>
    },
    StreamFn = pi_openai:create([{api_key, <<"test-key">>}]),
    Context = #{messages => [pi_message:user(<<"hi">>)], tools => []},
    Options = #{api_key => <<"test-key">>, signal => pi_signal:create()},
    Self = self(),
    Emit = fun(Event) -> Self ! {sse_event, Event} end,
    Final = StreamFn(Model, Context, Options, Emit),
    ?assertEqual(<<"Hello">>, pi_message:text(Final)),
    ?assertEqual(stop, maps:get(stop_reason, Final)),
    ?assertEqual(5, maps:get(total_tokens, maps:get(usage, Final))),
    Deltas = iolist_to_binary([D || {text_delta, _I, D, _P} <- collect_events()]),
    ?assertEqual(<<"Hello">>, Deltas),
    gen_tcp:close(Listen).

http_error_status_test() ->
    {ok, Listen} = gen_tcp:listen(0, [
        binary, {packet, raw}, {active, false}, {reuseaddr, true}
    ]),
    {ok, Port} = inet:port(Listen),
    Body = <<"{\"error\":{\"message\":\"rate limit exceeded\"}}">>,
    _Server = spawn(fun() ->
        case gen_tcp:accept(Listen, 5000) of
            {ok, Socket} ->
                _ = gen_tcp:recv(Socket, 0, 2000),
                Header =
                    <<"HTTP/1.1 429 Too Many Requests\r\ncontent-type: application/json\r\ncontent-length: ",
                        (integer_to_binary(byte_size(Body)))/binary,
                        "\r\nconnection: close\r\n\r\n">>,
                gen_tcp:send(Socket, <<Header/binary, Body/binary>>),
                _ = gen_tcp:recv(Socket, 0, 1000),
                gen_tcp:close(Socket);
            {error, _} ->
                ok
        end
    end),
    Model = (model())#{
        base_url =>
            <<"http://localhost:", (integer_to_binary(Port))/binary, "/v1">>
    },
    StreamFn = pi_openai:create([{api_key, <<"test-key">>}]),
    Context = #{messages => [pi_message:user(<<"hi">>)], tools => []},
    Options = #{api_key => <<"test-key">>, signal => pi_signal:create()},
    Final = StreamFn(Model, Context, Options, fun(_) -> ok end),
    ?assertEqual(error, maps:get(stop_reason, Final)),
    case maps:get(error_message, Final) of
        Error when is_binary(Error) ->
            ?assertNotEqual(nomatch, binary:match(Error, <<"429">>)),
            ?assertNotEqual(nomatch, binary:match(Error, <<"rate limit">>));
        Other ->
            erlang:error({unexpected_error_message, Other})
    end,
    gen_tcp:close(Listen).
