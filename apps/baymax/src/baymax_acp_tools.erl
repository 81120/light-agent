-module(baymax_acp_tools).

-export([build/1, build_child/1, format_error/1]).

-spec build(map()) -> [pi_tool:tool()].
-spec build_child(map()) -> [pi_tool:tool()].
-spec format_error(term()) -> binary().

build(Bridge) ->
    Caps = maps:get(client_caps, Bridge),
    Base = [
        read_tool(Bridge),
        write_tool(Bridge),
        list_files_tool(Bridge),
        search_code_tool(Bridge),
        bash_tool(Bridge)
    ],
    Tools0 =
        baymax_tools:with_web_search(Base) ++
            [
                baymax_plan_tool:create(Bridge)
            ],
    Tools =
        case maps:get(elicitation_form, Caps, false) of
            true -> Tools0 ++ [baymax_ask_user:create(Bridge)];
            false -> Tools0
        end,
    Tools.

build_child(Bridge) ->
    Tools0 = baysub_web_search(
        [
            read_tool(Bridge),
            list_files_tool(Bridge),
            search_code_tool(Bridge)
        ]
    ),
    Tools0.

list_files_tool(Bridge) ->
    pi_list_files:create(maps:get(cwd, Bridge)).

search_code_tool(Bridge) ->
    pi_search_code:create(maps:get(cwd, Bridge)).

baysub_web_search(Tools) ->
    baymax_tools:with_web_search(Tools).

read_tool(Bridge) ->
    Cwd = maps:get(cwd, Bridge),
    Caps = maps:get(client_caps, Bridge),
    case maps:get(fs_read, Caps, false) of
        true -> client_read_tool(Bridge);
        false -> pi_read_file:create(Cwd)
    end.

bash_tool(Bridge) ->
    Cwd = maps:get(cwd, Bridge),
    Caps = maps:get(client_caps, Bridge),
    case maps:get(terminal, Caps, false) of
        true -> client_terminal_tool(Bridge);
        false -> pi_bash:create(Cwd)
    end.

client_read_tool(Bridge) ->
    Cwd = maps:get(cwd, Bridge),
    pi_tool:build(
        <<"read_file">>,
        <<"Read a UTF-8 text file. Returns at most 2000 lines by default. Use offset ",
            "and limit to page through larger files.">>,
        read_schema(),
        fun(Context) ->
            read_execute(
                Bridge,
                Cwd,
                maps:get(args, Context),
                maps:get(signal, Context)
            )
        end,
        [{label, <<"Read file">>}]
    ).

read_schema() ->
    pi_schema:obj(
        [
            {<<"path">>,
                pi_schema:str([{description, <<"Path to the file">>}])},
            {<<"offset">>,
                pi_schema:int([
                    {description,
                        <<"1-based line number to start reading from (default 1)">>}
                ])},
            {<<"limit">>,
                pi_schema:int([
                    {description,
                        <<"Maximum number of lines to return (default 2000)">>}
                ])}
        ],
        [{required, [<<"path">>]}]
    ).

read_execute(Bridge, Cwd, Args, Signal) ->
    try
        case pi_signal:aborted(Signal) of
            true ->
                tool_error(<<"Operation aborted">>);
            false ->
                read_execute_unsafe(Bridge, Cwd, Args, Signal)
        end
    catch
        error:Reason ->
            tool_error(format_term(Reason))
    end.

read_execute_unsafe(Bridge, Cwd, Args, Signal) ->
    Path = pi_tool_helpers:string_arg(Args, <<"path">>),
    Offset = max(1, pi_tool_helpers:int_arg(Args, <<"offset">>, 1)),
    Limit = max(1, pi_tool_helpers:int_arg(Args, <<"limit">>, 2000)),
    Abs = acp_protocol:absolute_path(Cwd, Path),
    Params = #{
        <<"sessionId">> => maps:get(session_id, Bridge),
        <<"path">> => Abs,
        <<"line">> => Offset,
        <<"limit">> => Limit
    },
    case client_call(Bridge, <<"fs/read_text_file">>, Params) of
        {ok, #{<<"content">> := Content}} when is_binary(Content) ->
            case pi_signal:aborted(Signal) of
                true ->
                    tool_error(<<"Operation aborted">>);
                false ->
                    Details = #{
                        <<"path">> => Path,
                        <<"absolute_path">> => Abs,
                        <<"offset">> => Offset,
                        <<"limit">> => Limit
                    },
                    pi_tool:text(Content, [{details, Details}])
            end;
        {ok, _} ->
            tool_error(<<"Invalid response from fs/read_text_file">>);
        {error, Error} ->
            tool_error(
                <<"Could not read ", Path/binary, ": ",
                    (format_error(Error))/binary>>
            )
    end.

write_tool(Bridge) ->
    Cwd = maps:get(cwd, Bridge),
    pi_tool:build(
        <<"write_file">>,
        <<"Create or overwrite a UTF-8 text file. Parent directories must exist.">>,
        write_schema(),
        fun(Context) ->
            write_execute(
                Bridge,
                Cwd,
                maps:get(args, Context),
                maps:get(signal, Context)
            )
        end,
        [{label, <<"Write file">>}]
    ).

write_schema() ->
    pi_schema:obj(
        [
            {<<"path">>,
                pi_schema:str([{description, <<"Path to the file">>}])},
            {<<"content">>,
                pi_schema:str([{description, <<"Full file contents">>}])}
        ],
        [{required, [<<"path">>, <<"content">>]}]
    ).

client_terminal_tool(Bridge) ->
    Cwd = maps:get(cwd, Bridge),
    pi_tool:build(
        <<"bash">>,
        <<"Run a command with sh -c and return combined stdout/stderr. Commands run in ",
            "the client terminal in the agent's working directory.">>,
        pi_schema:obj(
            [
                {<<"command">>,
                    pi_schema:str([
                        {description, <<"Shell command to execute">>}
                    ])}
            ],
            [{required, [<<"command">>]}]
        ),
        fun(Context) ->
            terminal_execute(
                Bridge,
                Cwd,
                maps:get(args, Context),
                maps:get(signal, Context)
            )
        end,
        [{label, <<"Run shell command">>}]
    ).

terminal_execute(Bridge, Cwd, Args, Signal) ->
    Command = pi_tool_helpers:string_arg(Args, <<"command">>),
    case pi_signal:aborted(Signal) of
        true ->
            tool_error(<<"Operation aborted">>);
        false ->
            terminal_run(Bridge, Cwd, Command, Signal)
    end.

terminal_run(Bridge, Cwd, Command, Signal) ->
    CreateParams = #{
        <<"sessionId">> => maps:get(session_id, Bridge),
        <<"command">> => <<"sh">>,
        <<"args">> => [<<"-c">>, Command],
        <<"env">> => [],
        <<"cwd">> => Cwd
    },
    case client_call(Bridge, <<"terminal/create">>, CreateParams) of
        {ok, #{<<"terminalId">> := TerminalId}} when is_binary(TerminalId) ->
            try
                terminal_finish(Bridge, TerminalId, Command, Signal)
            after
                _ = client_call(
                    Bridge,
                    <<"terminal/release">>,
                    #{
                        <<"sessionId">> => maps:get(session_id, Bridge),
                        <<"terminalId">> => TerminalId
                    }
                )
            end;
        {ok, _} ->
            tool_error(<<"Invalid response from terminal/create">>);
        {error, Error} ->
            tool_error(
                <<"Could not create terminal: ", (format_error(Error))/binary>>
            )
    end.

terminal_finish(Bridge, TerminalId, Command, Signal) ->
    Params = #{
        <<"sessionId">> => maps:get(session_id, Bridge),
        <<"terminalId">> => TerminalId
    },
    case client_call(Bridge, <<"terminal/wait_for_exit">>, Params, 300000) of
        {ok, ExitStatus} when is_map(ExitStatus) ->
            case pi_signal:aborted(Signal) of
                true ->
                    tool_error(<<"Operation aborted">>);
                false ->
                    terminal_output_result(
                        Bridge, TerminalId, Command, ExitStatus
                    )
            end;
        {error, timeout} ->
            _ = client_call(Bridge, <<"terminal/kill">>, Params),
            Output = terminal_output_text(Bridge, Params),
            tool_error(
                <<"Command timed out after 300000ms\n", Output/binary>>
            );
        {error, Error} ->
            tool_error(
                <<"Terminal wait failed: ", (format_error(Error))/binary>>
            )
    end.

terminal_output_result(Bridge, TerminalId, Command, ExitStatus) ->
    Params = #{
        <<"sessionId">> => maps:get(session_id, Bridge),
        <<"terminalId">> => TerminalId
    },
    Output = terminal_output_text(Bridge, Params),
    ExitCode = maps:get(<<"exitCode">>, ExitStatus, null),
    SignalName = maps:get(<<"signal">>, ExitStatus, null),
    Details = #{
        <<"command">> => Command,
        <<"terminal_id">> => TerminalId,
        <<"exit_code">> => ExitCode
    },
    case {ExitCode, SignalName} of
        {0, _} ->
            Text =
                case Output of
                    <<>> -> <<"(no output)">>;
                    _ -> Output
                end,
            pi_tool:text(Text, [{details, Details}]);
        {_, Signal} when is_binary(Signal) ->
            pi_tool:text(
                <<"Command was killed by signal ", Signal/binary, "\n",
                    Output/binary>>,
                [{details, Details}, {is_error, true}]
            );
        _ ->
            CodeText =
                case ExitCode of
                    N when is_integer(N) -> integer_to_binary(N);
                    _ -> <<"?">>
                end,
            pi_tool:text(
                <<"Command exited with code ", CodeText/binary, "\n",
                    Output/binary>>,
                [{details, Details}, {is_error, true}]
            )
    end.

terminal_output_text(Bridge, Params) ->
    case client_call(Bridge, <<"terminal/output">>, Params) of
        {ok, #{<<"output">> := Output} = Result} when is_binary(Output) ->
            case maps:get(<<"truncated">>, Result, false) of
                true ->
                    <<Output/binary, "\n[output truncated by client]">>;
                _ ->
                    Output
            end;
        _ ->
            <<>>
    end.

write_execute(Bridge, Cwd, Args, Signal) ->
    try
        case pi_signal:aborted(Signal) of
            true ->
                tool_error(<<"Operation aborted">>);
            false ->
                write_execute_unsafe(Bridge, Cwd, Args, Signal)
        end
    catch
        error:Reason ->
            tool_error(format_term(Reason))
    end.

write_execute_unsafe(Bridge, Cwd, Args, Signal) ->
    Path = pi_tool_helpers:string_arg(Args, <<"path">>),
    Content = pi_tool_helpers:string_arg(Args, <<"content">>),
    Abs = acp_protocol:absolute_path(Cwd, Path),
    case read_existing(Bridge, Abs) of
        {ok, OldText} ->
            case pi_signal:aborted(Signal) of
                true ->
                    tool_error(<<"Operation aborted">>);
                false ->
                    write_new(Bridge, Path, Abs, Content, OldText, Signal)
            end;
        {error, Error} ->
            tool_error(
                <<"Could not read ", Path/binary, " before writing: ",
                    Error/binary>>
            )
    end.

write_new(Bridge, Path, Abs, Content, OldText, Signal) ->
    case write_content(Bridge, Abs, Content) of
        ok ->
            case pi_signal:aborted(Signal) of
                true ->
                    tool_error(<<"Operation aborted">>);
                false ->
                    Bytes = byte_size(Content),
                    Details = #{
                        <<"path">> => Path,
                        <<"absolute_path">> => Abs,
                        <<"bytes">> => Bytes,
                        <<"old_text">> => OldText,
                        <<"new_text">> => Content
                    },
                    pi_tool:text(
                        <<"Wrote ", (integer_to_binary(Bytes))/binary,
                            " bytes to ", Path/binary>>,
                        [{details, Details}]
                    )
            end;
        {error, Error} ->
            tool_error(
                <<"Could not write ", Path/binary, ": ",
                    (format_error(Error))/binary>>
            )
    end.

read_existing(Bridge, Abs) ->
    Caps = maps:get(client_caps, Bridge),
    case maps:get(fs_read, Caps, false) of
        true ->
            Params = #{
                <<"sessionId">> => maps:get(session_id, Bridge),
                <<"path">> => Abs
            },
            case client_call(Bridge, <<"fs/read_text_file">>, Params) of
                {ok, #{<<"content">> := Content}} when is_binary(Content) ->
                    {ok, Content};
                {ok, _} ->
                    {error, <<"Invalid response from fs/read_text_file">>};
                {error, Error} ->
                    case not_found(Error) of
                        true -> {ok, nil};
                        false -> {error, format_error(Error)}
                    end
            end;
        false ->
            case file:read_file(Abs) of
                {ok, Content} -> {ok, Content};
                {error, enoent} -> {ok, nil};
                {error, Reason} -> {error, format_term(Reason)}
            end
    end.

not_found({-32002, _Message}) -> true;
not_found({-32002, _Message, _Data}) -> true;
not_found(_) -> false.

write_content(Bridge, Abs, Content) ->
    Caps = maps:get(client_caps, Bridge),
    case maps:get(fs_write, Caps, false) of
        true ->
            Params = #{
                <<"sessionId">> => maps:get(session_id, Bridge),
                <<"path">> => Abs,
                <<"content">> => Content
            },
            case client_call(Bridge, <<"fs/write_text_file">>, Params) of
                {ok, _} -> ok;
                {error, Error} -> {error, Error}
            end;
        false ->
            file:write_file(Abs, Content)
    end.

client_call(Bridge, Method, Params) ->
    client_call(Bridge, Method, Params, 30000).

client_call(Bridge, Method, Params, Timeout) ->
    acp:call_client(
        maps:get(conn, Bridge),
        maps:get(session_id, Bridge),
        Method,
        Params,
        Timeout
    ).

tool_error(Message) ->
    pi_tool:text(Message, [{is_error, true}]).

format_error(cancelled) ->
    <<"cancelled">>;
format_error(timeout) ->
    <<"timed out">>;
format_error(connection_closed) ->
    <<"ACP connection closed">>;
format_error({Code, Message, _Data}) when
    is_integer(Code), is_binary(Message)
->
    <<Message/binary, " (", (integer_to_binary(Code))/binary, ")">>;
format_error({_Code, Message, _Data}) when is_binary(Message) ->
    Message;
format_error({Code, Message}) when is_integer(Code), is_binary(Message) ->
    <<Message/binary, " (", (integer_to_binary(Code))/binary, ")">>;
format_error({_Code, Message}) when is_binary(Message) ->
    Message;
format_error(Other) ->
    format_term(Other).

format_term(Term) ->
    unicode:characters_to_binary(io_lib:format("~p", [Term])).
