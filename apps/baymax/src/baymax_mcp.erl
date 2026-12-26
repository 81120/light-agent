-module(baymax_mcp).

-behaviour(gen_server).

-export([start_servers/2, stop_servers/1, start/3, call_tool/4]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2]).

-spec start_servers([map()], binary()) ->
    {ok, [pid()], [pi_tool:tool()], [{binary(), binary(), binary()}]}.
-spec stop_servers([pid()]) -> ok.
-spec start(binary(), map(), binary()) ->
    {ok, pid(), [pi_tool:tool()]} | {error, term()}.
-spec call_tool(pid(), binary(), map(), timeout()) ->
    {ok, map()} | {error, term()}.

start_servers(Servers, Cwd) ->
    lists:foldl(
        fun(Server, {ok, Pids, Tools, Notices}) ->
            Name = maps:get(<<"name">>, Server, <<"mcp">>),
            case start(Name, Server, Cwd) of
                {ok, Pid, ServerTools} ->
                    {ok, [Pid | Pids], Tools ++ ServerTools, Notices};
                {error, Reason} ->
                    Notice = {
                        <<"warning">>,
                        <<"MCP server unavailable">>,
                        iolist_to_binary([
                            <<"Server ">>,
                            Name,
                            <<": ">>,
                            format_reason(Reason)
                        ])
                    },
                    {ok, Pids, Tools, [Notice | Notices]}
            end
        end,
        {ok, [], [], []},
        Servers
    ).

stop_servers(Pids) ->
    lists:foreach(
        fun(Pid) ->
            _ =
                try
                    gen_server:stop(Pid, shutdown, 2000)
                catch
                    _:_ -> ok
                end
        end,
        Pids
    ),
    ok.

start(Name, Server, Cwd) ->
    case command_available(Server) of
        false ->
            {error, {spawn_failed, enoent}};
        true ->
            start_server(Name, Server, Cwd)
    end.

command_available(#{<<"type">> := <<"http">>}) ->
    true;
command_available(Server) ->
    Command = binary_to_list(maps:get(<<"command">>, Server)),
    filelib:is_regular(Command).

start_server(Name, Server, Cwd) ->
    Opts = #{server => Server, name => Name, cwd => Cwd},
    case gen_server:start_link(?MODULE, Opts, []) of
        {ok, Pid} ->
            try
                {ok, _Init} = request(
                    Pid,
                    <<"initialize">>,
                    #{
                        <<"protocolVersion">> => <<"2025-06-18">>,
                        <<"capabilities">> => #{},
                        <<"clientInfo">> => #{
                            <<"name">> => <<"baymax">>,
                            <<"version">> => baymax:version()
                        }
                    },
                    15000
                ),
                _ = notify(Pid, <<"notifications/initialized">>, #{}),
                case list_tools(Pid, nil, []) of
                    {ok, RawTools} ->
                        {ok, Pid, build_tools(Pid, Name, RawTools)};
                    {error, Reason} ->
                        _ = stop_servers([Pid]),
                        {error, Reason}
                end
            catch
                _Class:_Reason ->
                    _ = stop_servers([Pid]),
                    {error, initialization_failed}
            end;
        {error, Reason} ->
            {error, Reason}
    end.

call_tool(Pid, Tool, Arguments, Timeout) ->
    try
        gen_server:call(
            Pid,
            {request, <<"tools/call">>,
                #{
                    <<"name">> => Tool, <<"arguments">> => Arguments
                },
                Timeout},
            add_timeout(Timeout)
        )
    catch
        exit:_ -> {error, timeout}
    end.

add_timeout(infinity) -> infinity;
add_timeout(Timeout) -> Timeout + 1000.

list_tools(Pid, Cursor, Acc) ->
    Params =
        case Cursor of
            nil -> #{};
            _ -> #{<<"cursor">> => Cursor}
        end,
    case request(Pid, <<"tools/list">>, Params, 15000) of
        {ok, Result} when is_map(Result) ->
            Tools =
                case maps:get(<<"tools">>, Result, []) of
                    List when is_list(List) -> List;
                    _ -> []
                end,
            Acc1 = lists:reverse(Tools, Acc),
            case maps:get(<<"nextCursor">>, Result, nil) of
                Next when is_binary(Next), Next =/= <<>> ->
                    list_tools(Pid, Next, Acc1);
                _ ->
                    {ok, lists:reverse(Acc1)}
            end;
        {ok, _} ->
            {ok, lists:reverse(Acc)};
        {error, Reason} ->
            {error, Reason}
    end.

build_tools(Pid, ServerName, RawTools) ->
    lists:filtermap(
        fun
            (RawTool) when is_map(RawTool) ->
                case maps:get(<<"name">>, RawTool, nil) of
                    ToolName when is_binary(ToolName), ToolName =/= <<>> ->
                        AName = pi_tool_name(ServerName, ToolName),
                        Desc0 = maps:get(<<"description">>, RawTool, <<>>),
                        Desc =
                            case Desc0 of
                                D when is_binary(D), D =/= <<>> ->
                                    <<"MCP server ", ServerName/binary, ": ",
                                        D/binary>>;
                                _ ->
                                    <<"MCP tool ", ToolName/binary,
                                        " on server ", ServerName/binary>>
                            end,
                        Schema = mcp_schema(
                            maps:get(<<"inputSchema">>, RawTool, #{})
                        ),
                        Tool = pi_tool:build(
                            AName,
                            Desc,
                            Schema,
                            fun(Context) ->
                                execute_mcp_tool(
                                    Pid,
                                    ServerName,
                                    ToolName,
                                    maps:get(args, Context),
                                    maps:get(signal, Context)
                                )
                            end,
                            [{label, ToolName}]
                        ),
                        {true, Tool};
                    _ ->
                        false
                end;
            (_) ->
                false
        end,
        RawTools
    ).

mcp_schema(Schema) when is_map(Schema) -> Schema;
mcp_schema(_) -> pi_schema:obj([]).

pi_tool_name(ServerName, ToolName) ->
    iolist_to_binary([
        <<"mcp__">>,
        sanitize_name(ServerName),
        <<"__">>,
        sanitize_name(ToolName)
    ]).

sanitize_name(Bin) ->
    <<
        <<
            case
                (C >= $a andalso C =< $z) orelse
                    (C >= $A andalso C =< $Z) orelse
                    (C >= $0 andalso C =< $9) orelse C =:= $_ orelse
                    C =:= $-
            of
                true -> C;
                false -> $_
            end
        >>
     || <<C>> <= Bin
    >>.

execute_mcp_tool(Pid, ServerName, ToolName, Args, Signal) ->
    case pi_signal:aborted(Signal) of
        true ->
            pi_tool:text(<<"Operation aborted">>, [{is_error, true}]);
        false ->
            case call_tool(Pid, ToolName, Args, 300000) of
                {ok, Result} when is_map(Result) ->
                    mcp_result_to_tool(ServerName, ToolName, Result);
                {ok, _} ->
                    pi_tool:text(
                        <<"Invalid response from MCP tool">>,
                        [{is_error, true}]
                    );
                {error, Reason} ->
                    pi_tool:text(
                        <<"MCP tool failed: ", (format_reason(Reason))/binary>>,
                        [{is_error, true}]
                    )
            end
    end.

mcp_result_to_tool(ServerName, ToolName, Result) ->
    IsError =
        case maps:get(<<"isError">>, Result, false) of
            true -> true;
            _ -> false
        end,
    Content = maps:get(<<"content">>, Result, []),
    Parts =
        case Content of
            List when is_list(List) ->
                lists:flatmap(fun mcp_content_parts/1, List);
            _ ->
                []
        end,
    Parts1 =
        case Parts of
            [] -> [{text, <<"(no output)">>}];
            _ -> Parts
        end,
    Details = #{
        <<"mcp">> => #{
            <<"server">> => ServerName,
            <<"tool">> => ToolName
        }
    },
    Structured = maps:get(<<"structuredContent">>, Result, nil),
    pi_tool:result(Parts1, Details, Structured, IsError, false).

mcp_content_parts(#{<<"type">> := <<"text">>, <<"text">> := Text}) when
    is_binary(Text)
->
    [{text, Text}];
mcp_content_parts(#{<<"type">> := <<"image">>} = Block) ->
    case
        {
            maps:get(<<"data">>, Block, nil),
            maps:get(<<"mimeType">>, Block, nil)
        }
    of
        {Data, Mime} when is_binary(Data), is_binary(Mime) ->
            try base64:decode(Data) of
                Raw -> [{image, Raw, Mime}]
            catch
                _:_ -> [{text, <<"[invalid MCP image]">>}]
            end;
        _ ->
            [{text, <<"[MCP image]">>}]
    end;
mcp_content_parts(#{<<"type">> := <<"resource">>, <<"resource">> := R}) when
    is_map(R)
->
    Uri = maps:get(<<"uri">>, R, <<>>),
    case maps:get(<<"text">>, R, nil) of
        Text when is_binary(Text) ->
            [{text, <<"[resource ", Uri/binary, "]\n", Text/binary>>}];
        _ ->
            [{text, <<"[resource ", Uri/binary, " (binary)]">>}]
    end;
mcp_content_parts(#{<<"type">> := <<"resource_link">>} = Block) ->
    Uri = maps:get(<<"uri">>, Block, <<>>),
    Name = maps:get(<<"name">>, Block, Uri),
    [{text, <<"[resource_link ", Name/binary, " ", Uri/binary, "]">>}];
mcp_content_parts(_) ->
    [].

request(Pid, Method, Params, Timeout) ->
    try
        gen_server:call(
            Pid, {request, Method, Params, Timeout}, add_timeout(Timeout)
        )
    catch
        exit:_ -> {error, timeout}
    end.

notify(Pid, Method, Params) ->
    gen_server:call(Pid, {notify, Method, Params}, 5000).

init(Opts) ->
    process_flag(trap_exit, true),
    Server = maps:get(server, Opts),
    Name = maps:get(name, Opts),
    Cwd = maps:get(cwd, Opts),
    Type = maps:get(<<"type">>, Server, <<"stdio">>),
    Base = #{
        name => Name,
        server => Server,
        cwd => Cwd,
        next_id => 1,
        pending => #{}
    },
    case Type of
        <<"http">> ->
            {ok, Base#{transport => http, session_header => nil}};
        <<"sse">> ->
            {stop, unsupported_transport};
        _ ->
            start_stdio(Base, Server, Cwd)
    end.

start_stdio(State, Server, Cwd) ->
    Command = binary_to_list(maps:get(<<"command">>, Server)),
    Args = [
        binary_to_list(A)
     || A <- maps:get(<<"args">>, Server, [])
    ],
    Env = [
        {
            binary_to_list(maps:get(<<"name">>, E)),
            binary_to_list(maps:get(<<"value">>, E))
        }
     || E <- maps:get(<<"env">>, Server, [])
    ],
    PortOpts0 = [binary, exit_status, use_stdio, {args, Args}, {env, Env}],
    PortOpts =
        case filelib:is_dir(Cwd) of
            true -> [{cd, binary_to_list(Cwd)} | PortOpts0];
            false -> PortOpts0
        end,
    try open_port({spawn_executable, Command}, PortOpts) of
        Port ->
            {ok, State#{
                transport => stdio,
                port => Port,
                buffer => <<>>
            }}
    catch
        _:Reason ->
            {stop, {spawn_failed, Reason}}
    end.

handle_call({request, Method, Params, Timeout}, From, State) ->
    case maps:get(transport, State) of
        http ->
            case http_rpc(State, Method, Params, Timeout) of
                {ok, Result, State1} ->
                    {reply, {ok, Result}, State1};
                {error, Reason, State1} ->
                    {reply, {error, Reason}, State1};
                {error, Reason} ->
                    {reply, {error, Reason}, State}
            end;
        stdio ->
            Id = maps:get(next_id, State),
            Request = acp_protocol:rpc_request(Id, Method, Params),
            send_line(State, Request),
            Timer =
                case Timeout of
                    infinity -> nil;
                    _ -> erlang:send_after(Timeout, self(), {mcp_timeout, Id})
                end,
            Entry = #{from => From, timer => Timer, method => Method},
            Pending = (maps:get(pending, State))#{Id => Entry},
            {noreply, State#{
                next_id := Id + 1,
                pending := Pending
            }}
    end;
handle_call({notify, Method, Params}, _From, State) ->
    case maps:get(transport, State) of
        http ->
            Body = acp_protocol:encode(
                acp_protocol:rpc_notification(Method, Params)
            ),
            _ = http_post(State, Body, 5000),
            {reply, ok, State};
        stdio ->
            Notification = acp_protocol:rpc_notification(Method, Params),
            send_line(State, Notification),
            {reply, ok, State}
    end;
handle_call(_Request, _From, State) ->
    {reply, {error, unknown_call}, State}.

handle_cast(_Message, State) ->
    {noreply, State}.

handle_info({Port, {data, Data}}, State) ->
    case maps:get(port, State, undefined) of
        Port ->
            Buffer = <<(maps:get(buffer, State))/binary, Data/binary>>,
            {Lines, Rest} = split_lines(Buffer),
            State1 = lists:foldl(
                fun handle_line/2, State#{buffer := <<>>}, Lines
            ),
            {noreply, State1#{buffer := Rest, port := Port}};
        _ ->
            {noreply, State}
    end;
handle_info({Port, {exit_status, Status}}, State) ->
    case maps:get(port, State, undefined) of
        Port ->
            fail_pending({mcp_closed, Status}, State),
            {stop, {mcp_exit, Status}, State};
        _ ->
            {noreply, State}
    end;
handle_info({mcp_timeout, Id}, State) ->
    Pending = maps:get(pending, State),
    case maps:find(Id, Pending) of
        error ->
            {noreply, State};
        {ok, Entry} ->
            reply_entry(Entry, {error, timeout}),
            State1 = maybe_cancel_request(Id, maps:get(method, Entry), State),
            {noreply, State1#{
                pending := maps:remove(Id, Pending)
            }}
    end;
handle_info({'EXIT', Port, Reason}, State) ->
    case maps:get(port, State, undefined) of
        Port ->
            fail_pending({mcp_closed, Reason}, State),
            {stop, {mcp_exit, Reason}, State};
        _ ->
            {noreply, State}
    end;
handle_info(_Message, State) ->
    {noreply, State}.

terminate(_Reason, State) ->
    fail_pending(closed, State),
    case maps:get(port, State, undefined) of
        undefined ->
            ok;
        Port ->
            _ =
                try
                    port_close(Port)
                catch
                    _:_ -> ok
                end,
            ok
    end,
    ok.

fail_pending(Reason, State) ->
    maps:foreach(
        fun(_Id, Entry) ->
            cancel_timer(maps:get(timer, Entry)),
            reply_entry(Entry, {error, Reason})
        end,
        maps:get(pending, State, #{})
    ),
    ok.

maybe_cancel_request(Id, Method, State) ->
    case maps:get(transport, State) of
        stdio ->
            Notification = acp_protocol:rpc_notification(
                <<"notifications/cancelled">>,
                #{
                    <<"requestId">> => Id,
                    <<"reason">> => <<"timeout">>
                }
            ),
            send_line(State, Notification);
        _ ->
            ok
    end,
    _ = Method,
    State.

send_line(State, Message) ->
    Line = acp_protocol:encode(Message),
    Port = maps:get(port, State),
    _ = port_command(Port, [Line, <<"\n">>]),
    ok.

split_lines(Bin) ->
    split_lines(Bin, []).

split_lines(Bin, Acc) ->
    case binary:split(Bin, <<"\n">>) of
        [Line, Rest] ->
            Trimmed = string:trim(Line),
            case Trimmed of
                <<>> -> split_lines(Rest, Acc);
                _ -> split_lines(Rest, [Trimmed | Acc])
            end;
        [Rest] ->
            {lists:reverse(Acc), Rest}
    end.

handle_line(Line, State) ->
    case acp_protocol:parse_line(Line) of
        {ok, Message} when is_map(Message) ->
            handle_message(Message, State);
        _ ->
            State
    end.

handle_message(#{<<"method">> := Method, <<"id">> := Id} = Message, State) ->
    Params = maps:get(<<"params">>, Message, #{}),
    Reply = mcp_server_request_reply(Method, Params),
    Response = acp_protocol:rpc_result(Id, Reply),
    send_line(State, Response),
    State;
handle_message(#{<<"method">> := _Method}, State) ->
    State;
handle_message(#{<<"id">> := Id} = Message, State) ->
    Pending = maps:get(pending, State),
    case trim_id(Id) of
        error ->
            State;
        {ok, Key} ->
            case maps:find(Key, Pending) of
                error ->
                    State;
                {ok, Entry} ->
                    cancel_timer(maps:get(timer, Entry)),
                    reply_entry(Entry, rpc_reply(Message)),
                    State#{pending := maps:remove(Key, Pending)}
            end
    end;
handle_message(_Message, State) ->
    State.

mcp_server_request_reply(<<"ping">>, _Params) ->
    #{};
mcp_server_request_reply(<<"roots/list">>, _Params) ->
    #{<<"roots">> => []};
mcp_server_request_reply(_Method, _Params) ->
    #{}.

rpc_reply(#{<<"error">> := Error}) when is_map(Error) ->
    Code = maps:get(<<"code">>, Error, -32603),
    Message = maps:get(<<"message">>, Error, <<"MCP error">>),
    {error, {Code, Message}};
rpc_reply(#{<<"result">> := Result}) ->
    {ok, Result};
rpc_reply(_) ->
    {error, invalid_response}.

trim_id(Id) when is_integer(Id); is_binary(Id) -> {ok, Id};
trim_id(_) -> error.

reply_entry(Entry, Reply) ->
    gen_server:reply(maps:get(from, Entry), Reply).

cancel_timer(nil) ->
    ok;
cancel_timer(Timer) ->
    _ = erlang:cancel_timer(Timer),
    ok.

http_rpc(State, Method, Params, Timeout) ->
    Id = maps:get(next_id, State),
    Request = acp_protocol:rpc_request(Id, Method, Params),
    Body = acp_protocol:encode(Request),
    State1 = State#{next_id := Id + 1},
    case http_post(State1, Body, Timeout) of
        {ok, Result, State2} ->
            {ok, Result, State2};
        {error, Reason, State2} ->
            {error, Reason, State2};
        {error, Reason} ->
            {error, Reason, State1}
    end.

http_post(State, Body, Timeout) ->
    Server = maps:get(server, State),
    Url = binary_to_list(maps:get(<<"url">>, Server)),
    Headers0 = [
        {"content-type", "application/json"},
        {"accept", "application/json, text/event-stream"}
    ],
    Headers1 = [
        {
            binary_to_list(maps:get(<<"name">>, H)),
            binary_to_list(maps:get(<<"value">>, H))
        }
     || H <- maps:get(<<"headers">>, Server, [])
    ],
    Headers2 =
        case maps:get(session_header, State, nil) of
            nil ->
                Headers0 ++ Headers1;
            Sid ->
                [{"mcp-session-id", binary_to_list(Sid)} | Headers0] ++
                    Headers1
        end,
    HttpOpts = [{timeout, Timeout}, {connect_timeout, min(Timeout, 10000)}],
    ReqOpts = [{body_format, binary}],
    case http_request(Url, Headers2, Body, HttpOpts, ReqOpts) of
        {ok, 200, RespHeaders, RespBody} ->
            State1 = capture_session_header(RespHeaders, State),
            case parse_http_payload(RespHeaders, RespBody) of
                {ok, Message} ->
                    case rpc_reply(Message) of
                        {ok, Result} ->
                            {ok, Result, State1};
                        {error, Reason} ->
                            {error, Reason, State1}
                    end;
                error ->
                    {error, invalid_http_response, State1}
            end;
        {ok, Status, RespHeaders, _RespBody} when
            Status =:= 202; Status =:= 204
        ->
            State1 = capture_session_header(RespHeaders, State),
            {ok, #{}, State1};
        {ok, Status, _RespHeaders, RespBody} ->
            Message = iolist_to_binary([
                <<"HTTP ">>,
                integer_to_binary(Status),
                <<": ">>,
                binary_part(RespBody, 0, min(byte_size(RespBody), 200))
            ]),
            {error, Message};
        {error, Reason} ->
            {error, Reason}
    end.

http_request(Url, Headers, Body, HttpOpts, ReqOpts) ->
    try
        {ok, _} = application:ensure_all_started(inets),
        _ =
            case Url of
                "https" ++ _ -> application:ensure_all_started(ssl);
                _ -> ok
            end,
        case
            httpc:request(
                post,
                {Url, Headers, "application/json", Body},
                HttpOpts,
                ReqOpts
            )
        of
            {ok, {{_Version, Status, _Phrase}, RespHeaders, RespBody}} ->
                {ok, Status, RespHeaders, RespBody};
            {error, Reason} ->
                {error, Reason}
        end
    catch
        Class:Error ->
            {error, {Class, Error}}
    end.

capture_session_header(Headers, State) ->
    case
        lists:filtermap(
            fun
                ({Name, Value}) ->
                    case string:lowercase(Name) of
                        "mcp-session-id" ->
                            {true, unicode:characters_to_binary(Value)};
                        _ ->
                            false
                    end;
                (_) ->
                    false
            end,
            Headers
        )
    of
        [Sid | _] -> State#{session_header := Sid};
        [] -> State
    end.

parse_http_payload(Headers, Body) ->
    ContentType = header_value("content-type", Headers),
    case binary:match(ContentType, <<"text/event-stream">>) of
        nomatch ->
            try json:decode(Body) of
                Map when is_map(Map) -> {ok, Map};
                _ -> error
            catch
                _:_ -> error
            end;
        _ ->
            parse_sse_messages(Body)
    end.

header_value(Name, Headers) ->
    Lower = string:lowercase(Name),
    case
        lists:filtermap(
            fun
                ({HName, HValue}) ->
                    case string:lowercase(HName) of
                        Lower -> {true, unicode:characters_to_binary(HValue)};
                        _ -> false
                    end;
                (_) ->
                    false
            end,
            Headers
        )
    of
        [V | _] -> V;
        [] -> <<>>
    end.

parse_sse_messages(Body) ->
    Lines = binary:split(Body, <<"\n">>, [global]),
    Data = [
        string:trim(binary_part(L, 5, byte_size(L) - 5))
     || L <- Lines,
        binary:match(string:trim(L), <<"data:">>) =:= {0, 5}
    ],
    parse_sse_data(Data).

parse_sse_data([]) ->
    error;
parse_sse_data(Data) ->
    lists:foldl(
        fun(Line, Acc) ->
            case Acc of
                {ok, _} ->
                    Acc;
                error ->
                    try json:decode(Line) of
                        Map when is_map(Map) ->
                            case
                                maps:is_key(<<"result">>, Map) orelse
                                    maps:is_key(<<"error">>, Map)
                            of
                                true -> {ok, Map};
                                false -> error
                            end;
                        _ ->
                            error
                    catch
                        _:_ -> error
                    end
            end
        end,
        error,
        Data
    ).

format_reason(Reason) when is_binary(Reason) ->
    Reason;
format_reason({Code, Message}) when is_integer(Code), is_binary(Message) ->
    iolist_to_binary([
        Message,
        <<" (">>,
        integer_to_binary(Code),
        <<")">>
    ]);
format_reason(Reason) ->
    unicode:characters_to_binary(io_lib:format("~p", [Reason])).
