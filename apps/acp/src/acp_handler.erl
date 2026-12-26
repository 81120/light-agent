-module(acp_handler).

-export([
    initialize_result/1,
    new_session/2,
    load_session/2,
    resume_session/2,
    list_sessions/2,
    delete_session/3,
    set_title/4,
    set_mode/3,
    set_config_option/4,
    session_options/2,
    start_prompt/4,
    start_prompt/5,
    cancel_session/2,
    authenticate/3,
    logout/2,
    auth_status/2,
    handle_extension/5,
    handle_extension_notification/4,
    session_ready/2,
    cancel_child/3
]).

-export_type([context/0]).

-type context() :: #{
    session_id := binary(),
    cwd := binary(),
    mcp_servers := [map()],
    client_caps := map(),
    conn := pid(),
    opts := map(),
    atom() => term()
}.

-callback initialize_result() -> map().
-callback new_session(context()) ->
    {ok, pid()} | {ok, pid(), map()} | {error, term()}.
-callback load_session(context()) ->
    {ok, pid(), [map()]} | {ok, pid(), [map()], map()} | {error, term()}.
-callback resume_session(context()) ->
    {ok, pid()} | {ok, pid(), map()} | {error, term()}.
-callback list_sessions(context()) ->
    {ok, [map()], binary() | nil} | {error, term()}.
-callback delete_session(binary(), context()) -> ok | {error, term()}.
-callback set_title(binary(), binary(), context()) ->
    {ok, binary()} | {error, term()}.
-callback set_mode(pid(), binary()) -> {ok, binary()} | {error, term()}.
-callback set_config_option(pid(), binary(), binary() | boolean()) ->
    {ok, [map()]} | {error, term()}.
-callback session_options(context()) -> {ok, map()} | {error, term()}.
-callback start_prompt(pid(), term(), binary()) -> ok | {error, term()}.
-callback start_prompt_content(pid(), term(), binary(), [map()]) ->
    ok | {error, term()}.
-callback cancel_session(pid()) -> ok.
-callback authenticate(binary(), map()) -> ok | {error, term()}.
-callback logout(map()) -> ok | {error, term()}.
-callback auth_status(map()) -> {ok, map()} | {error, term()}.
-callback handle_extension(binary(), term(), term(), map()) ->
    {ok, term()} | {error, integer(), binary(), term()} | not_handled.
-callback handle_extension_notification(binary(), term(), map()) ->
    ok | not_handled.
-callback session_ready(pid()) -> ok.
-callback cancel_child(binary(), pid()) -> ok | {error, term()}.

-optional_callbacks([
    resume_session/1,
    list_sessions/1,
    delete_session/2,
    set_title/3,
    set_mode/2,
    set_config_option/3,
    session_options/1,
    start_prompt_content/4,
    authenticate/2,
    logout/1,
    auth_status/1,
    handle_extension/4,
    handle_extension_notification/3,
    session_ready/1,
    cancel_child/2
]).

-spec initialize_result(module()) -> map().
-spec new_session(module(), context()) ->
    {ok, pid(), map()} | {error, term()}.
-spec load_session(module(), context()) ->
    {ok, pid(), [map()], map()} | {error, term()}.
-spec resume_session(module(), context()) ->
    {ok, pid(), map()} | {error, term()}.
-spec list_sessions(module(), context()) ->
    {ok, [map()], binary() | nil} | {error, term()}.
-spec delete_session(module(), binary(), context()) -> ok | {error, term()}.
-spec set_title(module(), binary(), binary(), context()) ->
    {ok, binary()} | {error, term()}.
-spec set_mode(module(), pid(), binary()) -> {ok, binary()} | {error, term()}.
-spec set_config_option(
    module(), pid(), binary(), binary() | boolean()
) -> {ok, [map()]} | {error, term()}.
-spec session_options(module(), context()) -> {ok, map()} | {error, term()}.
-spec start_prompt(module(), pid(), term(), binary()) ->
    ok | {error, term()}.
-spec start_prompt(module(), pid(), term(), binary(), [map()]) ->
    ok | {error, term()}.
-spec cancel_session(module(), pid()) -> ok.
-spec authenticate(module(), binary(), map()) -> ok | {error, term()}.
-spec logout(module(), map()) -> ok | {error, term()}.
-spec auth_status(module(), map()) -> {ok, map()} | {error, term()}.
-spec handle_extension(module(), binary(), term(), term(), map()) ->
    {ok, term()} | {error, integer(), binary(), term()} | not_handled.
-spec handle_extension_notification(module(), binary(), term(), map()) ->
    ok | not_handled.
-spec session_ready(module(), pid()) -> ok.
-spec cancel_child(module(), binary(), pid()) -> ok | {error, term()}.

initialize_result(Handler) ->
    Handler:initialize_result().

new_session(Handler, Context) ->
    try Handler:new_session(Context) of
        {ok, Pid} when is_pid(Pid) -> {ok, Pid, #{}};
        {ok, Pid, Extra} when is_pid(Pid), is_map(Extra) -> {ok, Pid, Extra};
        {error, Reason} -> {error, Reason};
        Other -> {error, Other}
    catch
        Class:Reason -> {error, {Class, Reason}}
    end.

load_session(Handler, Context) ->
    try Handler:load_session(Context) of
        {ok, Pid, Updates} when is_pid(Pid), is_list(Updates) ->
            {ok, Pid, Updates, #{}};
        {ok, Pid, Updates, Extra} when
            is_pid(Pid), is_list(Updates), is_map(Extra)
        ->
            {ok, Pid, Updates, Extra};
        {error, Reason} ->
            {error, Reason};
        Other ->
            {error, Other}
    catch
        Class:Reason -> {error, {Class, Reason}}
    end.

resume_session(Handler, Context) ->
    optional(
        Handler,
        resume_session,
        [Context],
        fun
            ({ok, Pid}) when is_pid(Pid) -> {ok, Pid, #{}};
            ({ok, Pid, Extra}) when is_pid(Pid), is_map(Extra) ->
                {ok, Pid, Extra};
            ({error, Reason}) ->
                {error, Reason};
            (Other) ->
                {error, Other}
        end
    ).

list_sessions(Handler, Context) ->
    optional(
        Handler,
        list_sessions,
        [Context],
        fun
            ({ok, Sessions}) when is_list(Sessions) ->
                {ok, Sessions, nil};
            ({ok, Sessions, Cursor}) when
                is_list(Sessions), is_binary(Cursor)
            ->
                {ok, Sessions, Cursor};
            ({ok, Sessions, nil}) when is_list(Sessions) ->
                {ok, Sessions, nil};
            ({error, Reason}) ->
                {error, Reason};
            (Other) ->
                {error, Other}
        end
    ).

delete_session(Handler, SessionId, Context) ->
    optional(
        Handler,
        delete_session,
        [SessionId, Context],
        fun
            (ok) -> ok;
            ({error, Reason}) -> {error, Reason};
            (Other) -> {error, Other}
        end
    ).

set_title(Handler, SessionId, Title, Context) ->
    optional(
        Handler,
        set_title,
        [SessionId, Title, Context],
        fun
            ({ok, Stored}) when is_binary(Stored) -> {ok, Stored};
            ({error, Reason}) -> {error, Reason};
            (Other) -> {error, Other}
        end
    ).

set_mode(Handler, Pid, ModeId) ->
    optional(
        Handler,
        set_mode,
        [Pid, ModeId],
        fun
            ({ok, Actual}) when is_binary(Actual) -> {ok, Actual};
            (ok) -> {ok, ModeId};
            ({error, Reason}) -> {error, Reason};
            (Other) -> {error, Other}
        end
    ).

set_config_option(Handler, Pid, ConfigId, Value) ->
    optional(
        Handler,
        set_config_option,
        [Pid, ConfigId, Value],
        fun
            ({ok, Options}) when is_list(Options) -> {ok, Options};
            ({error, Reason}) -> {error, Reason};
            (Other) -> {error, Other}
        end
    ).

session_options(Handler, Context) ->
    optional(
        Handler,
        session_options,
        [Context],
        fun
            ({ok, Options}) when is_map(Options) -> {ok, Options};
            ({error, Reason}) -> {error, Reason};
            (Other) -> {error, Other}
        end
    ).

start_prompt(Handler, Pid, RequestId, Text) ->
    try Handler:start_prompt(Pid, RequestId, Text) of
        ok -> ok;
        {error, Reason} -> {error, Reason};
        Other -> {error, Other}
    catch
        Class:Reason -> {error, {Class, Reason}}
    end.

start_prompt(Handler, Pid, RequestId, Text, Blocks) ->
    _ = code:ensure_loaded(Handler),
    case erlang:function_exported(Handler, start_prompt_content, 4) of
        true ->
            try Handler:start_prompt_content(Pid, RequestId, Text, Blocks) of
                ok -> ok;
                {error, Reason} -> {error, Reason};
                Other -> {error, Other}
            catch
                Class:Reason -> {error, {Class, Reason}}
            end;
        false ->
            start_prompt(Handler, Pid, RequestId, Text)
    end.

cancel_session(Handler, Pid) ->
    _ =
        try
            _ = Handler:cancel_session(Pid),
            ok
        catch
            _:_ -> ok
        end,
    ok.

authenticate(Handler, MethodId, Context) ->
    optional(
        Handler,
        authenticate,
        [MethodId, Context],
        fun
            (ok) -> ok;
            ({error, Reason}) -> {error, Reason};
            (Other) -> {error, Other}
        end
    ).

logout(Handler, Context) ->
    optional(
        Handler,
        logout,
        [Context],
        fun
            (ok) -> ok;
            ({error, Reason}) -> {error, Reason};
            (Other) -> {error, Other}
        end
    ).

auth_status(Handler, Context) ->
    optional(
        Handler,
        auth_status,
        [Context],
        fun
            ({ok, Status}) when is_map(Status) -> {ok, Status};
            ({error, Reason}) -> {error, Reason};
            (Other) -> {error, Other}
        end
    ).

handle_extension(Handler, Method, Id, Params, Context) ->
    _ = code:ensure_loaded(Handler),
    case erlang:function_exported(Handler, handle_extension, 4) of
        false ->
            not_handled;
        true ->
            try Handler:handle_extension(Method, Id, Params, Context) of
                {ok, Result} -> {ok, Result};
                {error, Code, Message, Data} -> {error, Code, Message, Data};
                not_handled -> not_handled;
                Other -> {error, -32603, <<"Extension handler failed">>, Other}
            catch
                Class:Reason ->
                    {error, -32603, format_exception(Class, Reason), nil}
            end
    end.

handle_extension_notification(Handler, Method, Params, Context) ->
    _ = code:ensure_loaded(Handler),
    case erlang:function_exported(Handler, handle_extension_notification, 3) of
        false ->
            not_handled;
        true ->
            try
                Handler:handle_extension_notification(Method, Params, Context)
            of
                ok -> ok;
                not_handled -> not_handled;
                _ -> ok
            catch
                _:_ -> ok
            end
    end.

session_ready(Handler, Pid) ->
    _ = code:ensure_loaded(Handler),
    case erlang:function_exported(Handler, session_ready, 1) of
        false ->
            ok;
        true ->
            _ =
                try
                    Handler:session_ready(Pid),
                    ok
                catch
                    _:_ -> ok
                end,
            ok
    end.

cancel_child(Handler, ChildId, ParentPid) ->
    optional(
        Handler,
        cancel_child,
        [ChildId, ParentPid],
        fun
            (ok) -> ok;
            ({error, Reason}) -> {error, Reason};
            (Other) -> {error, Other}
        end
    ).

format_exception(Class, Reason) ->
    unicode:characters_to_binary(
        io_lib:format("~p:~p", [Class, Reason])
    ).

optional(Handler, Fun, Args, Normalize) ->
    _ = code:ensure_loaded(Handler),
    case erlang:function_exported(Handler, Fun, length(Args)) of
        false ->
            {error, method_not_found};
        true ->
            try apply(Handler, Fun, Args) of
                Result -> normalize_optional(Normalize, Result)
            catch
                Class:Reason -> {error, {Class, Reason}}
            end
    end.

normalize_optional(Normalize, Result) ->
    try Normalize(Result) of
        Normalized -> Normalized
    catch
        _:_ -> {error, Result}
    end.
