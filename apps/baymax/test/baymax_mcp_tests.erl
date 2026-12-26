-module(baymax_mcp_tests).

-include_lib("eunit/include/eunit.hrl").

-export([write_echo_server/1]).

temp_dir() ->
    Base =
        case os:getenv("TMPDIR") of
            false -> "/tmp";
            "" -> "/tmp";
            Value -> Value
        end,
    Name =
        "baymax_mcp_" ++
            integer_to_list(erlang:system_time(microsecond)) ++ "_" ++
            integer_to_list(erlang:unique_integer([positive])),
    Dir = filename:join(Base, Name),
    ok = file:make_dir(Dir),
    list_to_binary(Dir).

write_echo_server(Dir) ->
    Path = filename:join(Dir, "echo_mcp.escript"),
    Script =
        <<
            "#!/usr/bin/env escript\n"
            "main(_) -> loop().\n"
            "loop() ->\n"
            "  case io:get_line(standard_io, \"\") of\n"
            "    eof -> ok;\n"
            "    Line ->\n"
            "      Msg = json:decode(list_to_binary(string:trim(Line))),\n"
            "      handle(Msg), loop()\n"
            "  end.\n"
            "handle(#{<<\"method\">> := <<\"initialize\">>, <<\"id\">> := Id}) ->\n"
            "  send(#{<<\"jsonrpc\">> => <<\"2.0\">>, <<\"id\">> => Id,\n"
            "    <<\"result\">> => #{<<\"protocolVersion\">> => <<\"2025-06-18\">>,\n"
            "      <<\"capabilities\">> => #{},\n"
            "      <<\"serverInfo\">> => #{<<\"name\">> => <<\"echo\">>, <<\"version\">> => <<\"1.0\">>}}});\n"
            "handle(#{<<\"method\">> := <<\"notifications/initialized\">>}) -> ok;\n"
            "handle(#{<<\"method\">> := <<\"tools/list\">>, <<\"id\">> := Id}) ->\n"
            "  send(#{<<\"jsonrpc\">> => <<\"2.0\">>, <<\"id\">> => Id,\n"
            "    <<\"result\">> => #{<<\"tools\">> => [#{\n"
            "      <<\"name\">> => <<\"echo\">>,\n"
            "      <<\"description\">> => <<\"Echo text\">>,\n"
            "      <<\"inputSchema\">> => #{<<\"type\">> => <<\"object\">>,\n"
            "        <<\"properties\">> => #{<<\"text\">> => #{<<\"type\">> => <<\"string\">>}},\n"
            "        <<\"required\">> => [<<\"text\">>]}}]}});\n"
            "handle(#{<<\"method\">> := <<\"tools/call\">>, <<\"id\">> := Id,\n"
            "    <<\"params\">> := #{<<\"arguments\">> := Args}}) ->\n"
            "  Text = maps:get(<<\"text\">>, Args, <<>>),\n"
            "  send(#{<<\"jsonrpc\">> => <<\"2.0\">>, <<\"id\">> => Id,\n"
            "    <<\"result\">> => #{\n"
            "      <<\"content\">> => [#{<<\"type\">> => <<\"text\">>,\n"
            "        <<\"text\">> => <<\"echo: \", Text/binary>>}],\n"
            "      <<\"isError\">> => false}});\n"
            "handle(_) -> ok.\n"
            "send(Msg) -> io:put_chars([json:encode(Msg), \"\\n\"]).\n"
        >>,
    ok = file:write_file(Path, Script),
    ok = file:change_mode(Path, 8#755),
    Path.

spec_binary() ->
    case os:find_executable("escript") of
        false -> erlang:error(escript_not_found);
        Value -> unicode:characters_to_binary(Value)
    end.

echo_server(Dir) ->
    Script = write_echo_server(Dir),
    #{
        <<"name">> => <<"echo">>,
        <<"command">> => spec_binary(),
        <<"args">> => [Script],
        <<"env">> => []
    }.

start_and_call_test() ->
    Prev = process_flag(trap_exit, true),
    Dir = temp_dir(),
    try
        Server = echo_server(Dir),
        {ok, Pids, Tools, Notices} = baymax_mcp:start_servers(
            [Server], Dir
        ),
        ?assertEqual([], Notices),
        ?assertEqual(1, length(Pids)),
        ?assertEqual(1, length(Tools)),
        [Tool] = Tools,
        ?assertEqual(<<"mcp__echo__echo">>, maps:get(name, Tool)),
        Execute = maps:get(execute, Tool),
        Signal = pi_signal:create(),
        Result = Execute(#{
            tool_call_id => <<"call_1">>,
            args => #{<<"text">> => <<"hello">>},
            signal => Signal,
            on_update => fun(_) -> ok end
        }),
        ?assertEqual(false, maps:get(is_error, Result)),
        ?assertEqual(
            [{text, <<"echo: hello">>}], maps:get(parts, Result)
        ),
        ?assertEqual(ok, baymax_mcp:stop_servers(Pids))
    after
        process_flag(trap_exit, Prev),
        file:del_dir_r(Dir)
    end.

failure_notice_test() ->
    Prev = process_flag(trap_exit, true),
    Dir = temp_dir(),
    try
        Bad = #{
            <<"name">> => <<"broken">>,
            <<"command">> => <<"/nonexistent/mcp-server">>,
            <<"args">> => [],
            <<"env">> => []
        },
        {ok, Pids, Tools, Notices} = baymax_mcp:start_servers(
            [Bad], Dir
        ),
        ?assertEqual([], Pids),
        ?assertEqual([], Tools),
        ?assertEqual(1, length(Notices)),
        [{Severity, Title, Description}] = Notices,
        ?assertEqual(<<"warning">>, Severity),
        ?assertEqual(<<"MCP server unavailable">>, Title),
        ?assertNotEqual(nomatch, binary:match(Description, <<"broken">>))
    after
        process_flag(trap_exit, Prev),
        file:del_dir_r(Dir)
    end.

start_http_mcp() ->
    {ok, Listen} = gen_tcp:listen(0, [
        binary,
        {packet, raw},
        {active, false},
        {reuseaddr, true}
    ]),
    {ok, Port} = inet:port(Listen),
    Pid = spawn(fun() -> http_accept_loop(Listen) end),
    Url = iolist_to_binary([
        "http://127.0.0.1:",
        integer_to_binary(Port),
        "/mcp"
    ]),
    {Url, Pid, Listen}.

http_accept_loop(Listen) ->
    case gen_tcp:accept(Listen) of
        {ok, Socket} ->
            _ = handle_http_socket(Socket, <<>>),
            _ = gen_tcp:close(Socket),
            http_accept_loop(Listen);
        {error, closed} ->
            ok
    end.

handle_http_socket(Socket, Acc) ->
    case binary:split(Acc, <<"\r\n\r\n">>) of
        [Head, Rest] ->
            Length = content_length(Head),
            case byte_size(Rest) >= Length of
                true ->
                    Body = binary_part(Rest, 0, Length),
                    respond_http(Socket, Body);
                false ->
                    recv_more(Socket, Acc)
            end;
        [_] ->
            recv_more(Socket, Acc)
    end.

recv_more(Socket, Acc) ->
    case gen_tcp:recv(Socket, 0, 5000) of
        {ok, Data} when is_binary(Data) ->
            handle_http_socket(Socket, <<Acc/binary, Data/binary>>);
        {ok, _Other} ->
            ok;
        {error, _} ->
            ok
    end.

content_length(Head) ->
    Lines = binary:split(Head, <<"\r\n">>, [global]),
    lists:foldl(
        fun(Line, Acc) ->
            case binary:split(Line, <<":">>) of
                [Name, Value] ->
                    case string:lowercase(string:trim(Name)) of
                        <<"content-length">> ->
                            binary_to_integer(string:trim(Value));
                        _ ->
                            Acc
                    end;
                _ ->
                    Acc
            end
        end,
        0,
        Lines
    ).

respond_http(Socket, Body) ->
    Msg = json:decode(Body),
    case maps:is_key(<<"id">>, Msg) of
        true ->
            Id = maps:get(<<"id">>, Msg),
            Result = http_mcp_result(Msg),
            Resp = json:encode(#{
                <<"jsonrpc">> => <<"2.0">>,
                <<"id">> => Id,
                <<"result">> => Result
            }),
            send_http_response(Socket, 200, Resp);
        false ->
            send_http_response(Socket, 202, <<>>)
    end.

send_http_response(Socket, Status, Body0) ->
    Body = iolist_to_binary(Body0),
    Reason =
        case Status of
            200 -> <<"OK">>;
            202 -> <<"Accepted">>
        end,
    Head = iolist_to_binary([
        <<"HTTP/1.1 ">>,
        integer_to_binary(Status),
        <<" ">>,
        Reason,
        <<"\r\nContent-Type: application/json\r\n">>,
        <<"mcp-session-id: http-session-1\r\n">>,
        <<"Content-Length: ">>,
        integer_to_binary(byte_size(Body)),
        <<"\r\nConnection: close\r\n\r\n">>
    ]),
    _ = gen_tcp:send(Socket, [Head, Body]),
    ok.

http_mcp_result(#{<<"method">> := <<"initialize">>}) ->
    #{
        <<"protocolVersion">> => <<"2025-06-18">>,
        <<"capabilities">> => #{},
        <<"serverInfo">> => #{
            <<"name">> => <<"http-echo">>, <<"version">> => <<"1.0">>
        }
    };
http_mcp_result(#{<<"method">> := <<"tools/list">>}) ->
    #{
        <<"tools">> => [
            #{
                <<"name">> => <<"echo">>,
                <<"description">> => <<"Echo text">>,
                <<"inputSchema">> => #{
                    <<"type">> => <<"object">>,
                    <<"properties">> => #{
                        <<"text">> => #{<<"type">> => <<"string">>}
                    },
                    <<"required">> => [<<"text">>]
                }
            }
        ]
    };
http_mcp_result(#{<<"method">> := <<"tools/call">>, <<"params">> := Params}) ->
    Args = maps:get(<<"arguments">>, Params, #{}),
    Text = maps:get(<<"text">>, Args, <<>>),
    #{
        <<"content">> => [
            #{
                <<"type">> => <<"text">>,
                <<"text">> => <<"http echo: ", Text/binary>>
            }
        ],
        <<"isError">> => false
    };
http_mcp_result(_) ->
    #{}.

http_mcp_test() ->
    Prev = process_flag(trap_exit, true),
    try
        {Url, ServerPid, Listen} = start_http_mcp(),
        Server = #{
            <<"type">> => <<"http">>,
            <<"name">> => <<"remote">>,
            <<"url">> => Url,
            <<"headers">> => [
                #{<<"name">> => <<"X-Test">>, <<"value">> => <<"1">>}
            ]
        },
        {ok, Pids, Tools, Notices} = baymax_mcp:start_servers(
            [Server], <<"/tmp">>
        ),
        ?assertEqual([], Notices),
        ?assertEqual(1, length(Pids)),
        [Tool] = Tools,
        ?assertEqual(<<"mcp__remote__echo">>, maps:get(name, Tool)),
        Execute = maps:get(execute, Tool),
        Result = Execute(#{
            tool_call_id => <<"call_1">>,
            args => #{<<"text">> => <<"hi">>},
            signal => pi_signal:create(),
            on_update => fun(_) -> ok end
        }),
        ?assertEqual(
            [{text, <<"http echo: hi">>}], maps:get(parts, Result)
        ),
        ok = baymax_mcp:stop_servers(Pids),
        _ = gen_tcp:close(Listen),
        _ = ServerPid,
        ok
    after
        process_flag(trap_exit, Prev)
    end.
