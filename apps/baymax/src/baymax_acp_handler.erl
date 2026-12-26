-module(baymax_acp_handler).

-behaviour(acp_handler).

-export([
    initialize_result/0,
    new_session/1,
    load_session/1,
    resume_session/1,
    list_sessions/1,
    delete_session/2,
    set_title/3,
    set_mode/2,
    set_config_option/3,
    session_options/1,
    start_prompt/3,
    start_prompt_content/4,
    session_ready/1,
    auth_status/1,
    cancel_session/1
]).

-define(PAGE_SIZE, 50).

-spec initialize_result() -> map().
-spec new_session(acp_handler:context()) ->
    {ok, pid(), map()} | {error, term()}.
-spec load_session(acp_handler:context()) ->
    {ok, pid(), [map()], map()} | {error, term()}.
-spec resume_session(acp_handler:context()) ->
    {ok, pid(), map()} | {error, term()}.
-spec list_sessions(acp_handler:context()) ->
    {ok, [map()], binary() | nil} | {error, term()}.
-spec delete_session(binary(), acp_handler:context()) -> ok | {error, term()}.
-spec set_title(binary(), binary(), acp_handler:context()) ->
    {ok, binary()} | {error, term()}.
-spec set_mode(pid(), binary()) -> {ok, binary()} | {error, term()}.
-spec set_config_option(pid(), binary(), binary() | boolean()) ->
    {ok, [map()]} | {error, term()}.
-spec session_options(acp_handler:context()) -> {ok, map()} | {error, term()}.
-spec start_prompt(pid(), term(), binary()) -> ok | {error, term()}.
-spec start_prompt_content(pid(), term(), binary(), [map()]) ->
    ok | {error, term()}.
-spec session_ready(pid()) -> ok.
-spec auth_status(map()) -> {ok, map()} | {error, term()}.
-spec cancel_session(pid()) -> ok.

initialize_result() ->
    acp_protocol:initialize_result(#{
        name => <<"baymax">>,
        title => <<"Baymax">>,
        version => baymax:version(),
        capabilities => #{
            load_session => true,
            prompt_capabilities => #{
                image => true,
                audio => true,
                embedded_context => true
            },
            mcp_capabilities => #{http => true, sse => false},
            auth_status => true,
            session_capabilities => #{
                <<"list">> => #{},
                <<"delete">> => #{},
                <<"resume">> => #{},
                <<"close">> => #{},
                <<"title">> => #{},
                <<"options">> => #{},
                <<"additionalDirectories">> => #{},
                <<"systemPrompt">> => #{
                    <<"mode">> => #{<<"override">> => #{}}
                }
            }
        }
    }).

new_session(Context) ->
    SessionId = maps:get(session_id, Context),
    Cwd = maps:get(cwd, Context),
    Opts = maps:get(opts, Context),
    Mode = request_mode(<<"ask">>, Context),
    case baymax_acp_session:start_link(session_opts(Context, [], Mode, nil)) of
        {ok, Pid} ->
            persist_new_session(Opts, SessionId, Cwd, Mode),
            {ok, Pid, session_extra(Mode, maps:get(client_caps, Context))};
        {error, Reason} ->
            {error, Reason};
        Other ->
            {error, Other}
    end.

load_session(Context) ->
    restore_session(Context, true).

resume_session(Context) ->
    restore_session(Context, false).

restore_session(Context, Replay) ->
    SessionId = maps:get(session_id, Context),
    Opts = maps:get(opts, Context),
    StoreDir = maps:get(store_dir, Opts, false),
    case baymax_session_store:load(StoreDir, SessionId) of
        {ok, Stored} ->
            Messages = maps:get(messages, Stored, []),
            StoredMode = maps:get(mode, Stored, <<"ask">>),
            Mode = request_mode(StoredMode, Context),
            Title = maps:get(title, Stored, nil),
            Ops = session_opts(Context, Messages, Mode, Title),
            case baymax_acp_session:start_link(Ops) of
                {ok, Pid} ->
                    Extra = session_extra(
                        Mode, maps:get(client_caps, Context)
                    ),
                    case Replay of
                        true ->
                            Updates = baymax_acp_format:history_updates(
                                Messages, maps:get(cwd, Context)
                            ),
                            {ok, Pid, Updates, Extra};
                        false ->
                            {ok, Pid, Extra}
                    end;
                {error, Reason} ->
                    {error, Reason};
                Other ->
                    {error, Other}
            end;
        {error, Reason} ->
            {error, Reason}
    end.

list_sessions(Context) ->
    Opts = maps:get(opts, Context),
    StoreDir = maps:get(store_dir, Opts, false),
    Cwd = maps:get(cwd, Context, nil),
    Cursor = maps:get(cursor, Context, nil),
    case decode_cursor(Cursor) of
        {ok, Offset} ->
            case baymax_session_store:list(StoreDir) of
                {ok, Sessions} ->
                    Matching = [
                        Session
                     || Session <- Sessions,
                        cwd_matches(Cwd, maps:get(cwd, Session, <<>>))
                    ],
                    Paginate = paginate(Matching, Offset),
                    {SessionsPage, Next} = Paginate,
                    {ok,
                        [
                            session_info(Session)
                         || Session <- SessionsPage
                        ],
                        Next};
                {error, Reason} ->
                    {error, Reason}
            end;
        {error, Message} ->
            {error, {invalid_params, Message}}
    end.

delete_session(SessionId, Context) ->
    Opts = maps:get(opts, Context),
    StoreDir = maps:get(store_dir, Opts, false),
    baymax_session_store:delete(StoreDir, SessionId).

set_title(SessionId, Title, Context) ->
    case baymax_acp_session:normalize_title(Title) of
        {error, Reason} ->
            {error, Reason};
        {ok, Normalized} ->
            case maps:get(session_pid, Context, nil) of
                Pid when is_pid(Pid) ->
                    baymax_acp_session:set_title(Pid, Normalized);
                _ ->
                    set_stored_title(SessionId, Normalized, Context)
            end
    end.

set_stored_title(SessionId, Title, Context) ->
    Opts = maps:get(opts, Context),
    StoreDir = maps:get(store_dir, Opts, false),
    case baymax_session_store:load(StoreDir, SessionId) of
        {ok, Stored} ->
            Result = baymax_session_store:save(
                StoreDir, SessionId, Stored#{title => Title}
            ),
            case Result of
                ok -> {ok, Title};
                {error, Reason} -> {error, Reason}
            end;
        {error, Reason} ->
            {error, Reason}
    end.

set_mode(Pid, ModeId) ->
    baymax_acp_session:set_mode(Pid, ModeId).

set_config_option(Pid, ConfigId, Value) ->
    baymax_acp_session:set_config_option(Pid, ConfigId, Value).

session_options(Context) ->
    SessionId = maps:get(session_id, Context),
    ModeResult =
        case SessionId of
            Id when is_binary(Id), Id =/= <<>> ->
                Opts = maps:get(opts, Context),
                StoreDir = maps:get(store_dir, Opts, false),
                case baymax_session_store:load(StoreDir, SessionId) of
                    {ok, Stored} ->
                        {ok, maps:get(mode, Stored, <<"ask">>)};
                    {error, LoadReason} ->
                        {error, LoadReason}
                end;
            _ ->
                {ok, <<"ask">>}
        end,
    Caps = maps:get(client_caps, Context),
    case ModeResult of
        {ok, ModeId} -> {ok, session_extra(ModeId, Caps)};
        {error, ModeReason} -> {error, ModeReason}
    end.

start_prompt(Pid, RequestId, Text) ->
    baymax_acp_session:start_prompt(Pid, RequestId, Text).

start_prompt_content(Pid, RequestId, Text, Blocks) ->
    baymax_acp_session:start_prompt_content(Pid, RequestId, Text, Blocks).

session_ready(Pid) ->
    baymax_acp_session:session_ready(Pid).

auth_status(_Context) ->
    case baymax_config:get_config([<<"API_KEY">>, <<"OPENAI_API_KEY">>]) of
        ApiKey when is_binary(ApiKey), ApiKey =/= <<>> ->
            {ok, #{
                <<"state">> => <<"authenticated">>,
                <<"accounts">> => [
                    #{
                        <<"label">> => <<"OpenAI API key">>,
                        <<"description">> => <<"Configured via environment">>,
                        <<"active">> => true
                    }
                ]
            }};
        _ ->
            {ok, #{<<"state">> => <<"unauthenticated">>}}
    end.

cancel_session(Pid) ->
    baymax_acp_session:cancel(Pid).

session_opts(Context, Messages, Mode, Title) ->
    Base = maps:get(opts, Context),
    Opts0 = maps:merge(Base, #{
        session_id => maps:get(session_id, Context),
        cwd => maps:get(cwd, Context),
        client_caps => maps:get(client_caps, Context),
        conn => maps:get(conn, Context),
        messages => Messages,
        mode => Mode,
        title => Title,
        mcp_servers => maps:get(mcp_servers, Context, [])
    }),
    case maps:get(system_prompt, Context, nil) of
        nil ->
            Opts0;
        SystemPrompt ->
            Opts0#{system_prompt => SystemPrompt}
    end.

persist_new_session(Opts, SessionId, Cwd, Mode) ->
    StoreDir = maps:get(store_dir, Opts, false),
    Result = baymax_session_store:save(
        StoreDir,
        SessionId,
        #{
            cwd => Cwd,
            messages => [],
            title => nil,
            mode => Mode
        }
    ),
    case Result of
        ok ->
            ok;
        {error, Reason} ->
            io:format(
                standard_error,
                "baymax new session persist failed: ~p~n",
                [Reason]
            ),
            ok
    end.

session_extra(Mode, Caps) ->
    #{
        <<"modes">> => baymax_acp_session:modes_state(Mode),
        <<"configOptions">> => baymax_acp_session:config_options(Mode, Caps)
    }.

request_mode(Default, Context) ->
    Options = maps:get(config_options, Context, []),
    Caps = maps:get(client_caps, Context, #{}),
    lists:foldl(
        fun(Option, Acc) -> apply_config_option(Option, Acc, Caps) end,
        Default,
        Options
    ).

apply_config_option(#{config_id := <<"mode">>, value := Value}, Acc, _Caps) when
    is_binary(Value)
->
    case baymax_acp_session:valid_mode(Value) of
        true -> Value;
        false -> Acc
    end;
apply_config_option(
    #{config_id := <<"auto_approve">>, value := true}, Acc, Caps
) ->
    case maps:get(config_boolean, Caps, false) of
        true -> <<"code">>;
        false -> Acc
    end;
apply_config_option(_Option, Acc, _Caps) ->
    Acc.

cwd_matches(nil, _Cwd) -> true;
cwd_matches(Cwd, Cwd) -> true;
cwd_matches(_Filter, _Cwd) -> false.

session_info(Session) ->
    Base = #{
        <<"sessionId">> => maps:get(session_id, Session),
        <<"cwd">> => maps:get(cwd, Session, <<>>),
        <<"updatedAt">> => maps:get(updated_at, Session, <<>>)
    },
    case maps:get(title, Session, nil) of
        Title when is_binary(Title) ->
            Base#{<<"title">> => Title};
        _ ->
            Base
    end.

paginate(Sessions, Offset) ->
    Length = length(Sessions),
    SafeOffset =
        case Offset > Length of
            true -> Length;
            false -> Offset
        end,
    Remaining = lists:nthtail(SafeOffset, Sessions),
    case length(Remaining) > ?PAGE_SIZE of
        true ->
            Page = lists:sublist(Remaining, ?PAGE_SIZE),
            Next = encode_cursor(SafeOffset + ?PAGE_SIZE),
            {Page, Next};
        false ->
            {Remaining, nil}
    end.

encode_cursor(Offset) ->
    base64:encode(integer_to_binary(Offset)).

decode_cursor(nil) ->
    {ok, 0};
decode_cursor(Cursor) when is_binary(Cursor) ->
    try base64:decode(Cursor) of
        Bin ->
            try binary_to_integer(Bin) of
                N when N >= 0 -> {ok, N};
                _ -> {error, <<"Invalid cursor">>}
            catch
                _:_ -> {error, <<"Invalid cursor">>}
            end
    catch
        _:_ -> {error, <<"Invalid cursor">>}
    end.
