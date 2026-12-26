-module(acp).

-export([
    run/1,
    start_link/1,
    handle_line/2,
    call_client/5,
    session_update/3,
    session_update_sync/3,
    prompt_done/4,
    register_child/3,
    auth_status_update/2,
    elicitation_complete/2,
    elicit/4,
    elicit/5
]).

-spec run(map()) -> ok.
-spec start_link(map()) -> {ok, pid()} | {error, term()} | ignore.
-spec handle_line(pid(), binary()) -> ok.
-spec call_client(pid(), binary(), binary(), map(), timeout()) ->
    {ok, term()} | {error, term()}.
-spec session_update(pid(), binary(), map()) -> ok.
-spec session_update_sync(pid(), binary(), map()) -> ok | {error, term()}.
-spec prompt_done(pid(), binary(), term(), term()) -> ok.
-spec register_child(pid(), binary(), binary()) -> ok | {error, term()}.
-spec auth_status_update(pid(), map()) -> ok.
-spec elicitation_complete(pid(), binary()) -> ok.
-spec elicit(pid(), binary(), map(), timeout()) ->
    {ok, term()} | {error, term()}.
-spec elicit(pid(), binary(), binary(), map(), timeout()) ->
    {ok, term()} | {error, term()}.

run(Opts) ->
    setup_logger(),
    _ = io:setopts(standard_io, [binary, {encoding, latin1}]),
    ok = setup(Opts),
    {ok, Conn} = start_link(maps:remove(setup, Opts)),
    try
        read_loop(Conn)
    after
        stop_conn(Conn)
    end.

start_link(Opts) ->
    acp_conn:start_link(Opts).

handle_line(Conn, Line) ->
    acp_conn:handle_line(Conn, Line).

call_client(Conn, SessionId, Method, Params, Timeout) ->
    acp_conn:call_client(Conn, SessionId, Method, Params, Timeout).

session_update(Conn, SessionId, Update) ->
    acp_conn:session_update(Conn, SessionId, Update).

session_update_sync(Conn, SessionId, Update) ->
    acp_conn:session_update_sync(Conn, SessionId, Update).

prompt_done(Conn, SessionId, RequestId, Outcome) ->
    acp_conn:prompt_done(Conn, SessionId, RequestId, Outcome).

register_child(Conn, ParentId, ChildId) ->
    acp_conn:register_child(Conn, ParentId, ChildId).

auth_status_update(Conn, Status) ->
    acp_conn:auth_status_update(Conn, Status).

elicitation_complete(Conn, ElicitationId) ->
    acp_conn:elicitation_complete(Conn, ElicitationId).

elicit(Conn, SessionId, Params, Timeout) ->
    elicit(Conn, SessionId, <<"elicitation/create">>, Params, Timeout).

elicit(Conn, SessionId, Method, Params, Timeout) ->
    call_client(Conn, SessionId, Method, Params, Timeout).

setup(Opts) ->
    case maps:get(setup, Opts, undefined) of
        undefined -> ok;
        Fun when is_function(Fun, 0) -> Fun()
    end.

stop_conn(Conn) ->
    _ =
        try
            gen_server:stop(Conn, normal, 5000)
        catch
            _:_ -> ok
        end,
    ok.

read_loop(Conn) ->
    case io:get_line(standard_io, "") of
        eof ->
            ok;
        {error, _Reason} ->
            ok;
        Line when is_binary(Line) ->
            case blank_line(Line) of
                true ->
                    read_loop(Conn);
                false ->
                    case deliver_line(Conn, Line) of
                        ok -> read_loop(Conn);
                        closed -> ok
                    end
            end;
        _Other ->
            read_loop(Conn)
    end.

deliver_line(Conn, Line) ->
    try
        _ = handle_line(Conn, Line),
        ok
    catch
        exit:_ -> closed
    end.

blank_line(Line) ->
    lists:all(
        fun
            ($\s) -> true;
            ($\t) -> true;
            ($\r) -> true;
            ($\n) -> true;
            (_) -> false
        end,
        binary_to_list(Line)
    ).

setup_logger() ->
    _ = logger:remove_handler(default),
    _ = logger:add_handler(
        acp_stderr,
        logger_std_h,
        #{level => all, config => #{type => standard_error}}
    ),
    ok.
