-module(acp_test_handler).

-behaviour(acp_handler).
-behaviour(gen_server).

-export([
    initialize_result/0,
    new_session/1,
    load_session/1,
    start_prompt/3,
    cancel_session/1,
    authenticate/2,
    logout/1,
    auth_status/1,
    handle_extension/4,
    handle_extension_notification/3
]).

-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2]).

-spec initialize_result() -> map().
-spec new_session(acp_handler:context()) -> {ok, pid()} | {error, term()}.
-spec load_session(acp_handler:context()) ->
    {ok, pid(), [map()]} | {error, term()}.
-spec start_prompt(pid(), term(), binary()) -> ok | {error, term()}.
-spec cancel_session(pid()) -> ok.
-spec authenticate(binary(), map()) -> ok | {error, term()}.
-spec logout(map()) -> ok | {error, term()}.
-spec auth_status(map()) -> {ok, map()} | {error, term()}.
-spec handle_extension(binary(), term(), term(), map()) ->
    {ok, term()} | not_handled.
-spec handle_extension_notification(binary(), term(), map()) ->
    ok | not_handled.
-spec init(map()) -> {ok, map()}.
-spec handle_call(term(), {pid(), term()}, map()) ->
    {reply, term(), map()}.
-spec handle_cast(term(), map()) -> {noreply, map()}.
-spec handle_info(term(), map()) -> {noreply, map()} | {stop, term(), map()}.
-spec terminate(term(), map()) -> ok.

initialize_result() ->
    acp_protocol:initialize_result(#{
        name => <<"test-agent">>,
        title => <<"Test Agent">>,
        version => <<"1.0">>,
        capabilities => #{load_session => true}
    }).

new_session(#{opts := Opts} = Context) ->
    case maps:get(new_session_result, Opts, ok) of
        ok ->
            start_session(Context);
        {error, Reason} ->
            {error, Reason}
    end.

load_session(#{opts := Opts} = Context) ->
    case maps:get(load_result, Opts, not_found) of
        not_found ->
            {error, not_found};
        {error, Reason} ->
            {error, Reason};
        Updates when is_list(Updates) ->
            case start_session(Context) of
                {ok, Pid} -> {ok, Pid, Updates};
                {error, Reason} -> {error, Reason}
            end
    end.

start_prompt(Pid, RequestId, Text) ->
    gen_server:call(Pid, {start_prompt, RequestId, Text}, infinity).

cancel_session(Pid) ->
    _ = gen_server:call(Pid, cancel, infinity),
    ok.

authenticate(MethodId, #{opts := Opts}) ->
    case maps:get(auth, Opts, not_configured) of
        {method, MethodId} ->
            ok;
        require ->
            {error, auth_required};
        invalid ->
            {error, invalid_params};
        _ ->
            {error, {unknown_method, MethodId}}
    end.

logout(_Context) ->
    ok.

auth_status(#{opts := Opts}) ->
    {ok,
        maps:get(
            auth_status,
            Opts,
            #{<<"state">> => <<"not_required">>}
        )}.

handle_extension(<<"_echo">>, _Id, Params, _Context) ->
    {ok, #{<<"echo">> => Params}};
handle_extension(_Method, _Id, _Params, _Context) ->
    not_handled.

handle_extension_notification(<<"_note">>, Params, #{opts := Opts}) ->
    case maps:get(notify, Opts, nil) of
        Pid when is_pid(Pid) -> Pid ! {extension_note, Params};
        _ -> ok
    end,
    ok;
handle_extension_notification(_Method, _Params, _Context) ->
    not_handled.

start_session(Context) ->
    State = #{
        session_id => maps:get(session_id, Context),
        cwd => maps:get(cwd, Context),
        conn => maps:get(conn, Context),
        opts => maps:get(opts, Context)
    },
    gen_server:start_link(?MODULE, State, []).

init(State) ->
    notify(State, {session_started, self(), State}),
    {ok, State}.

handle_call({start_prompt, RequestId, Text}, _From, State) ->
    Mode = maps:get(prompt_mode, maps:get(opts, State), ok),
    case Mode of
        ok ->
            notify(State, {prompt_started, self(), RequestId, Text}),
            {reply, ok, State};
        busy ->
            {reply, {error, busy}, State};
        {error, Reason} ->
            {reply, {error, Reason}, State}
    end;
handle_call(cancel, _From, State) ->
    notify(State, {session_cancelled, self()}),
    {reply, ok, State};
handle_call(_Request, _From, State) ->
    {reply, {error, unknown_call}, State}.

handle_cast(_Message, State) ->
    {noreply, State}.

handle_info({stop, Reason}, State) ->
    {stop, Reason, State};
handle_info(_Message, State) ->
    {noreply, State}.

terminate(_Reason, State) ->
    notify(State, {session_stopped, self()}),
    ok.

notify(State, Message) ->
    case maps:get(notify, maps:get(opts, State), nil) of
        Pid when is_pid(Pid) -> Pid ! Message;
        _ -> ok
    end.
