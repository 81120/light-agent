-module(acp_protocol).

-export([
    parse_line/1,
    encode/1,
    rpc_result/2,
    rpc_error/4,
    rpc_notification/2,
    rpc_request/3,
    initialize_result/1,
    protocol_version/1,
    validate_initialize/1,
    validate_new_session/1,
    validate_load_session/1,
    validate_resume_session/1,
    validate_session_ref/1,
    validate_list_sessions/1,
    validate_session_options/1,
    validate_set_title/1,
    validate_set_mode/1,
    validate_set_config_option/1,
    validate_authenticate/1,
    validate_no_params/1,
    validate_prompt/1,
    normalize_client_caps/1,
    prompt_text/1,
    text_content/1,
    content_block/1,
    diff_content/2,
    diff_content/3,
    tool_call_fields/1,
    tool_call/3,
    tool_call_update/2,
    tool_call_update/3,
    prompt_result/1,
    absolute_path/2
]).

-export_type([stop_reason/0]).

-type stop_reason() ::
    end_turn | max_tokens | max_turn_requests | cancelled | refusal.

-spec parse_line(binary()) -> {ok, term()} | error.
-spec encode(term()) -> binary().
-spec rpc_result(term(), term()) -> map().
-spec rpc_error(term(), integer(), binary(), term()) -> map().
-spec rpc_notification(binary(), map()) -> map().
-spec rpc_request(term(), binary(), map()) -> map().
-spec initialize_result(map()) -> map().
-spec protocol_version(integer()) -> integer().
-spec validate_initialize(term()) ->
    {ok, map()} | {error, binary()}.
-spec validate_new_session(term()) ->
    {ok, map()} | {error, binary()}.
-spec validate_load_session(term()) ->
    {ok, map()} | {error, binary()}.
-spec validate_resume_session(term()) ->
    {ok, map()} | {error, binary()}.
-spec validate_session_ref(term()) ->
    {ok, #{session_id := binary()}} | {error, binary()}.
-spec validate_list_sessions(term()) ->
    {ok, map()} | {error, binary()}.
-spec validate_session_options(term()) ->
    {ok, map()} | {error, binary()}.
-spec validate_set_title(term()) ->
    {ok, map()} | {error, binary()}.
-spec validate_set_mode(term()) ->
    {ok, map()} | {error, binary()}.
-spec validate_set_config_option(term()) ->
    {ok, map()} | {error, binary()}.
-spec validate_authenticate(term()) ->
    {ok, #{method_id := binary()}} | {error, binary()}.
-spec validate_no_params(term()) -> {ok, map()} | {error, binary()}.
-spec validate_prompt(term()) ->
    {ok, map()} | {error, binary()}.
-spec normalize_client_caps(term()) -> map().
-spec prompt_text([term()]) -> {ok, binary()} | {error, binary()}.
-spec text_content(binary()) -> map().
-spec content_block(binary()) -> map().
-spec diff_content(binary(), binary()) -> map().
-spec diff_content(binary(), binary(), binary() | nil) -> map().
-spec tool_call_fields(map()) -> map().
-spec tool_call(binary(), binary(), map()) -> map().
-spec tool_call_update(binary(), binary()) -> map().
-spec tool_call_update(binary(), binary(), map()) -> map().
-spec prompt_result(stop_reason()) -> map().
-spec absolute_path(binary(), binary()) -> binary().

parse_line(Line) ->
    try json:decode(Line) of
        Value -> {ok, Value}
    catch
        _:_ -> error
    end.

encode(Term) ->
    iolist_to_binary(json:encode(sanitize(Term))).

sanitize(Value) when is_binary(Value) ->
    sanitize_binary(Value);
sanitize(Value) when is_map(Value) ->
    maps:from_list([
        {sanitize(Key), sanitize(Val)}
     || {Key, Val} <- maps:to_list(Value)
    ]);
sanitize(Value) when is_list(Value) ->
    [sanitize(Item) || Item <- Value];
sanitize(nil) ->
    null;
sanitize(Value) ->
    Value.

sanitize_binary(Value) ->
    case unicode:characters_to_binary(Value, utf8, utf8) of
        Good when is_binary(Good) ->
            Good;
        {error, Good, <<_Bad, Rest/binary>>} ->
            <<Good/binary, 16#EF, 16#BF, 16#BD,
                (sanitize_binary(Rest))/binary>>;
        {error, Good, <<>>} ->
            <<Good/binary, 16#EF, 16#BF, 16#BD>>;
        {incomplete, Good, _Rest} ->
            <<Good/binary, 16#EF, 16#BF, 16#BD>>
    end.

rpc_result(Id, Result) ->
    #{
        <<"jsonrpc">> => <<"2.0">>,
        <<"id">> => Id,
        <<"result">> => Result
    }.

rpc_error(Id, Code, Message, nil) ->
    #{
        <<"jsonrpc">> => <<"2.0">>,
        <<"id">> => Id,
        <<"error">> => #{<<"code">> => Code, <<"message">> => Message}
    };
rpc_error(Id, Code, Message, Data) ->
    #{
        <<"jsonrpc">> => <<"2.0">>,
        <<"id">> => Id,
        <<"error">> => #{
            <<"code">> => Code,
            <<"message">> => Message,
            <<"data">> => Data
        }
    }.

rpc_notification(Method, Params) ->
    #{
        <<"jsonrpc">> => <<"2.0">>,
        <<"method">> => Method,
        <<"params">> => Params
    }.

rpc_request(Id, Method, Params) ->
    #{
        <<"jsonrpc">> => <<"2.0">>,
        <<"id">> => Id,
        <<"method">> => Method,
        <<"params">> => Params
    }.

initialize_result(Info) ->
    Caps = maps:get(capabilities, Info, #{}),
    #{
        <<"protocolVersion">> => 1,
        <<"agentCapabilities">> => agent_capabilities(Caps),
        <<"agentInfo">> => #{
            <<"name">> => maps:get(name, Info),
            <<"title">> => maps:get(title, Info),
            <<"version">> => maps:get(version, Info)
        },
        <<"authMethods">> => maps:get(auth_methods, Info, [])
    }.

protocol_version(1) -> 1;
protocol_version(_RequestedVersion) -> 1.

agent_capabilities(Caps) ->
    PromptCaps = maps:get(prompt_capabilities, Caps, #{}),
    McpCaps = maps:get(mcp_capabilities, Caps, #{}),
    Base = #{
        <<"loadSession">> => maps:get(load_session, Caps, false),
        <<"promptCapabilities">> => #{
            <<"image">> => maps:get(image, PromptCaps, false),
            <<"audio">> => maps:get(audio, PromptCaps, false),
            <<"embeddedContext">> => maps:get(
                embedded_context, PromptCaps, false
            )
        },
        <<"mcpCapabilities">> => #{
            <<"http">> => maps:get(http, McpCaps, false),
            <<"sse">> => maps:get(sse, McpCaps, false)
        },
        <<"sessionCapabilities">> => maps:get(
            session_capabilities, Caps, #{}
        )
    },
    Auth = auth_capabilities(Caps),
    Base1 =
        case map_size(Auth) of
            0 -> Base;
            _ -> Base#{<<"auth">> => Auth}
        end,
    case maps:get(meta, Caps, nil) of
        Meta when is_map(Meta) -> Base1#{<<"_meta">> => Meta};
        _ -> Base1
    end.

auth_capabilities(Caps) ->
    Auth0 =
        case maps:get(auth_logout, Caps, false) of
            true -> #{<<"logout">> => #{}};
            _ -> #{}
        end,
    case maps:get(auth_status, Caps, false) of
        true -> Auth0#{<<"status">> => #{}};
        _ -> Auth0
    end.

validate_initialize(Params) when is_map(Params) ->
    case maps:get(<<"protocolVersion">>, Params, nil) of
        Version when is_integer(Version) ->
            CapsRaw = maps:get(<<"clientCapabilities">>, Params, #{}),
            case CapsRaw of
                Caps when is_map(Caps) ->
                    validate_initialize_info(
                        Version, normalize_client_caps(Caps), Params
                    );
                Caps when Caps =:= nil; Caps =:= null ->
                    validate_initialize_info(
                        Version, normalize_client_caps(#{}), Params
                    );
                _ ->
                    {error, <<"clientCapabilities must be an object">>}
            end;
        _ ->
            {error, <<"protocolVersion must be an integer">>}
    end;
validate_initialize(_) ->
    {error, <<"invalid initialize params">>}.

validate_initialize_info(Version, Caps, Params) ->
    case maps:get(<<"clientInfo">>, Params, nil) of
        Info when is_map(Info) ->
            {ok, #{
                protocol_version => Version,
                client_caps => Caps,
                client_info => Info
            }};
        Info when Info =:= nil; Info =:= null ->
            {ok, #{
                protocol_version => Version,
                client_caps => Caps,
                client_info => nil
            }};
        _ ->
            {error, <<"clientInfo must be an object">>}
    end.

validate_new_session(Params) when is_map(Params) ->
    Cwd = maps:get(<<"cwd">>, Params, nil),
    McpServers = maps:get(<<"mcpServers">>, Params, missing),
    case {Cwd, McpServers} of
        {C, missing} when is_binary(C) ->
            {error, <<"mcpServers is required">>};
        {C, Servers} when is_binary(C), is_list(Servers) ->
            case valid_mcp_servers(Servers) of
                false ->
                    {error, <<"invalid mcpServers configuration">>};
                true ->
                    case filename:pathtype(C) of
                        absolute ->
                            session_extras(Params, #{
                                cwd => C, mcp_servers => Servers
                            });
                        _ ->
                            {error, <<"cwd must be an absolute path">>}
                    end
            end;
        {C, _} when is_binary(C) ->
            {error, <<"mcpServers must be an array">>};
        _ ->
            {error, <<"cwd must be an absolute path">>}
    end;
validate_new_session(_) ->
    {error, <<"invalid session/new params">>}.

session_extras(Params, Base) ->
    case additional_directories(Params) of
        {ok, Dirs} ->
            case
                parse_system_prompt(maps:get(<<"systemPrompt">>, Params, nil))
            of
                {ok, Prompt} ->
                    case
                        parse_config_options(
                            maps:get(<<"configOptions">>, Params, missing)
                        )
                    of
                        {ok, Options} ->
                            Session = Base#{
                                additional_directories => Dirs,
                                system_prompt => Prompt,
                                config_options => Options
                            },
                            {ok, with_meta(Params, Session)};
                        {error, Message} ->
                            {error, Message}
                    end;
                {error, Message} ->
                    {error, Message}
            end;
        {error, Message} ->
            {error, Message}
    end.

additional_directories(Params) ->
    case maps:get(<<"additionalDirectories">>, Params, missing) of
        missing ->
            {ok, []};
        nil ->
            {ok, []};
        null ->
            {ok, []};
        Dirs when is_list(Dirs) ->
            case lists:all(fun valid_absolute_dir/1, Dirs) of
                true ->
                    {ok, Dirs};
                false ->
                    {error, <<"additionalDirectories must be absolute paths">>}
            end;
        _ ->
            {error, <<"additionalDirectories must be an array">>}
    end.

valid_absolute_dir(Dir) when is_binary(Dir), Dir =/= <<>> ->
    filename:pathtype(Dir) =:= absolute;
valid_absolute_dir(_) ->
    false.

parse_system_prompt(Value) when Value =:= nil; Value =:= null ->
    {ok, nil};
parse_system_prompt(#{<<"mode">> := Mode} = Params) when
    Mode =:= <<"append">>; Mode =:= <<"override">>
->
    case maps:get(<<"content">>, Params, missing) of
        Blocks when is_list(Blocks), Blocks =/= [] ->
            case prompt_text(Blocks) of
                {ok, Text} ->
                    {ok, #{mode => Mode, content => Text}};
                {error, _Message} ->
                    {error, <<"systemPrompt content must be text blocks">>}
            end;
        _ ->
            {error, <<"systemPrompt content must be a non-empty array">>}
    end;
parse_system_prompt(#{<<"mode">> := Mode}) when is_binary(Mode) ->
    {error, <<"unsupported systemPrompt mode: ", Mode/binary>>};
parse_system_prompt(_) ->
    {error, <<"systemPrompt must be an object with mode and content">>}.

parse_config_options(Value) when
    Value =:= missing; Value =:= nil; Value =:= null
->
    {ok, []};
parse_config_options(Options) when is_list(Options) ->
    parse_config_options(Options, [], #{});
parse_config_options(_) ->
    {error, <<"configOptions must be an array">>}.

parse_config_options([], Acc, _Seen) ->
    {ok, lists:reverse(Acc)};
parse_config_options([Entry | Rest], Acc, Seen) ->
    case parse_config_entry(Entry) of
        {ok, #{config_id := Id} = Normalized} ->
            case maps:is_key(Id, Seen) of
                true ->
                    {error, <<"duplicate configId: ", Id/binary>>};
                false ->
                    parse_config_options(
                        Rest,
                        [Normalized | Acc],
                        Seen#{Id => true}
                    )
            end;
        {error, Message} ->
            {error, Message}
    end;
parse_config_options(_, _, _) ->
    {error, <<"configOptions must be an array">>}.

parse_config_entry(Entry) when is_map(Entry) ->
    Id = maps:get(<<"configId">>, Entry, nil),
    Value = maps:get(<<"value">>, Entry, missing),
    Type = maps:get(<<"type">>, Entry, missing),
    case {Id, Value, Type} of
        {ConfigId, TextValue, _T} when
            is_binary(ConfigId), ConfigId =/= <<>>, is_binary(TextValue)
        ->
            case Type of
                <<"boolean">> ->
                    {error, <<"boolean config value requires a boolean">>};
                _ ->
                    {ok, #{
                        config_id => ConfigId,
                        value => TextValue,
                        type => select
                    }}
            end;
        {ConfigId, BoolValue, <<"boolean">>} when
            is_binary(ConfigId), ConfigId =/= <<>>, is_boolean(BoolValue)
        ->
            {ok, #{
                config_id => ConfigId, value => BoolValue, type => boolean
            }};
        {_ConfigId, BoolValue, _T} when is_boolean(BoolValue) ->
            {error, <<"boolean config value requires type boolean">>};
        _ ->
            {error, <<"invalid configOptions entry">>}
    end;
parse_config_entry(_) ->
    {error, <<"invalid configOptions entry">>}.

validate_load_session(Params) when is_map(Params) ->
    case session_id_param(Params) of
        {ok, SessionId} ->
            case validate_new_session(Params) of
                {ok, Session} ->
                    {ok, Session#{session_id => SessionId}};
                {error, Message} ->
                    {error, Message}
            end;
        {error, Message} ->
            {error, Message}
    end;
validate_load_session(_) ->
    {error, <<"invalid session/load params">>}.

validate_resume_session(Params) ->
    validate_load_session(Params).

validate_session_ref(Params) when is_map(Params) ->
    case session_id_param(Params) of
        {ok, SessionId} -> {ok, #{session_id => SessionId}};
        {error, Message} -> {error, Message}
    end;
validate_session_ref(_) ->
    {error, <<"invalid session params">>}.

session_id_param(Params) ->
    case maps:get(<<"sessionId">>, Params, nil) of
        Sid when is_binary(Sid), Sid =/= <<>> ->
            {ok, Sid};
        _ ->
            {error, <<"sessionId must be a string">>}
    end.

validate_list_sessions(Params) when is_map(Params) ->
    case optional_absolute_cwd(maps:get(<<"cwd">>, Params, nil)) of
        {ok, Cwd} ->
            case optional_cursor(maps:get(<<"cursor">>, Params, nil)) of
                {ok, Cursor} ->
                    {ok, #{cwd => Cwd, cursor => Cursor}};
                {error, Message} ->
                    {error, Message}
            end;
        {error, Message} ->
            {error, Message}
    end;
validate_list_sessions(_) ->
    {error, <<"invalid session/list params">>}.

optional_absolute_cwd(nil) ->
    {ok, nil};
optional_absolute_cwd(null) ->
    {ok, nil};
optional_absolute_cwd(Cwd) when is_binary(Cwd), Cwd =/= <<>> ->
    case filename:pathtype(Cwd) of
        absolute -> {ok, Cwd};
        _ -> {error, <<"cwd must be an absolute path">>}
    end;
optional_absolute_cwd(_) ->
    {error, <<"cwd must be an absolute path">>}.

optional_cursor(nil) ->
    {ok, nil};
optional_cursor(null) ->
    {ok, nil};
optional_cursor(Cursor) when is_binary(Cursor), Cursor =/= <<>> ->
    {ok, Cursor};
optional_cursor(_) ->
    {error, <<"cursor must be a non-empty string">>}.

validate_session_options(Params) when is_map(Params) ->
    case maps:get(<<"cwd">>, Params, nil) of
        Cwd when is_binary(Cwd), Cwd =/= <<>> ->
            case filename:pathtype(Cwd) of
                absolute ->
                    case additional_directories(Params) of
                        {ok, Dirs} ->
                            case optional_session_id_param(Params) of
                                {ok, SessionId} ->
                                    {ok, #{
                                        cwd => Cwd,
                                        additional_directories => Dirs,
                                        session_id => SessionId
                                    }};
                                {error, Message} ->
                                    {error, Message}
                            end;
                        {error, Message} ->
                            {error, Message}
                    end;
                _ ->
                    {error, <<"cwd must be an absolute path">>}
            end;
        _ ->
            {error, <<"cwd must be an absolute path">>}
    end;
validate_session_options(_) ->
    {error, <<"invalid session/options params">>}.

optional_session_id_param(Params) ->
    case maps:get(<<"sessionId">>, Params, nil) of
        nil -> {ok, nil};
        null -> {ok, nil};
        Sid when is_binary(Sid), Sid =/= <<>> -> {ok, Sid};
        _ -> {error, <<"sessionId must be a string">>}
    end.

validate_set_title(Params) when is_map(Params) ->
    case session_id_param(Params) of
        {ok, SessionId} ->
            case maps:get(<<"title">>, Params, nil) of
                Title when is_binary(Title) ->
                    {ok, #{session_id => SessionId, title => Title}};
                _ ->
                    {error, <<"title must be a string">>}
            end;
        {error, Message} ->
            {error, Message}
    end;
validate_set_title(_) ->
    {error, <<"invalid session/set_title params">>}.

validate_set_mode(Params) when is_map(Params) ->
    case session_id_param(Params) of
        {ok, SessionId} ->
            case maps:get(<<"modeId">>, Params, nil) of
                ModeId when is_binary(ModeId), ModeId =/= <<>> ->
                    {ok, #{session_id => SessionId, mode_id => ModeId}};
                _ ->
                    {error, <<"modeId must be a string">>}
            end;
        {error, Message} ->
            {error, Message}
    end;
validate_set_mode(_) ->
    {error, <<"invalid session/set_mode params">>}.

validate_set_config_option(Params) when is_map(Params) ->
    case session_id_param(Params) of
        {ok, SessionId} ->
            case
                parse_config_entry(#{
                    <<"configId">> => maps:get(<<"configId">>, Params, nil),
                    <<"value">> => maps:get(<<"value">>, Params, missing),
                    <<"type">> => maps:get(<<"type">>, Params, missing)
                })
            of
                {ok, Entry} ->
                    {ok, Entry#{session_id => SessionId}};
                {error, Message} ->
                    {error, Message}
            end;
        {error, Message} ->
            {error, Message}
    end;
validate_set_config_option(_) ->
    {error, <<"invalid session/set_config_option params">>}.

with_meta(Params, Map) ->
    case maps:get(<<"_meta">>, Params, nil) of
        Meta when is_map(Meta) -> Map#{meta => Meta};
        _ -> Map
    end.

valid_mcp_servers(Servers) ->
    lists:all(fun valid_mcp_server/1, Servers).

valid_mcp_server(#{<<"type">> := <<"http">>} = Server) ->
    remote_mcp_server(Server);
valid_mcp_server(#{<<"type">> := <<"sse">>} = Server) ->
    remote_mcp_server(Server);
valid_mcp_server(#{<<"type">> := Type}) when is_binary(Type) ->
    false;
valid_mcp_server(Server) when is_map(Server) ->
    Name = maps:get(<<"name">>, Server, nil),
    Command = maps:get(<<"command">>, Server, nil),
    Args = maps:get(<<"args">>, Server, []),
    Env = maps:get(<<"env">>, Server, []),
    is_binary(Name) andalso Name =/= <<>> andalso
        is_binary(Command) andalso Command =/= <<>> andalso
        valid_string_list(Args) andalso valid_named_values(Env);
valid_mcp_server(_) ->
    false.

remote_mcp_server(Server) ->
    Name = maps:get(<<"name">>, Server, nil),
    Url = maps:get(<<"url">>, Server, nil),
    Headers = maps:get(<<"headers">>, Server, []),
    is_binary(Name) andalso Name =/= <<>> andalso
        is_binary(Url) andalso Url =/= <<>> andalso
        valid_named_values(Headers).

valid_string_list(List) when is_list(List) ->
    lists:all(fun is_binary/1, List);
valid_string_list(_) ->
    false.

valid_named_values(List) when is_list(List) ->
    lists:all(
        fun
            (Entry) when is_map(Entry) ->
                is_binary(maps:get(<<"name">>, Entry, nil)) andalso
                    is_binary(maps:get(<<"value">>, Entry, nil));
            (_) ->
                false
        end,
        List
    );
valid_named_values(_) ->
    false.

validate_authenticate(Params) when is_map(Params) ->
    case maps:get(<<"methodId">>, Params, nil) of
        MethodId when is_binary(MethodId), MethodId =/= <<>> ->
            {ok, #{method_id => MethodId}};
        _ ->
            {error, <<"methodId must be a string">>}
    end;
validate_authenticate(_) ->
    {error, <<"invalid authenticate params">>}.

validate_no_params(Params) when Params =:= nil; Params =:= null ->
    {ok, #{}};
validate_no_params(Params) when is_map(Params) ->
    {ok, #{}};
validate_no_params(_) ->
    {error, <<"params must be an object">>}.

validate_prompt(Params) when is_map(Params) ->
    SessionId = maps:get(<<"sessionId">>, Params, nil),
    Blocks = maps:get(<<"prompt">>, Params, missing),
    case {SessionId, Blocks} of
        {Sid, Prompt} when is_binary(Sid), is_list(Prompt) ->
            case prompt_text(Prompt) of
                {ok, Text} ->
                    {ok, #{
                        session_id => Sid,
                        prompt_text => Text,
                        blocks => Prompt
                    }};
                {error, Message} ->
                    {error, Message}
            end;
        {Sid, _} when is_binary(Sid) ->
            {error, <<"prompt must be an array">>};
        _ ->
            {error, <<"sessionId must be a string">>}
    end;
validate_prompt(_) ->
    {error, <<"invalid session/prompt params">>}.

normalize_client_caps(Caps) when is_map(Caps) ->
    Fs = map_or_empty(maps:get(<<"fs">>, Caps, #{})),
    Session = map_or_empty(maps:get(<<"session">>, Caps, #{})),
    ConfigOptions = map_or_empty(
        maps:get(<<"configOptions">>, Session, #{})
    ),
    Auth = map_or_empty(maps:get(<<"auth">>, Caps, #{})),
    Elicitation = map_or_empty(maps:get(<<"elicitation">>, Caps, #{})),
    Base = #{
        fs_read => flag(Fs, <<"readTextFile">>),
        fs_write => flag(Fs, <<"writeTextFile">>),
        terminal => flag(Caps, <<"terminal">>),
        auth_terminal => flag(Auth, <<"terminal">>),
        elicitation_form => capability_present(
            maps:get(<<"form">>, Elicitation, nil)
        ),
        elicitation_url => capability_present(
            maps:get(<<"url">>, Elicitation, nil)
        ),
        subagents => capability_present(maps:get(<<"subagents">>, Caps, nil)),
        compaction => capability_present(
            maps:get(<<"compaction">>, Session, nil)
        ),
        config_boolean => maps:is_key(<<"boolean">>, ConfigOptions),
        notices => capability_present(maps:get(<<"notices">>, Session, nil)),
        plan => capability_present(maps:get(<<"plan">>, Caps, nil))
    },
    case maps:get(<<"_meta">>, Caps, nil) of
        Meta when is_map(Meta) -> Base#{meta => Meta};
        _ -> Base
    end;
normalize_client_caps(_) ->
    #{
        fs_read => false,
        fs_write => false,
        terminal => false,
        auth_terminal => false,
        elicitation_form => false,
        elicitation_url => false,
        subagents => false,
        compaction => false,
        config_boolean => false,
        notices => false,
        plan => false
    }.

capability_present(Value) when is_map(Value) -> true;
capability_present(_) -> false.

flag(Map, Key) ->
    case maps:get(Key, Map, false) of
        true -> true;
        _ -> false
    end.

prompt_text(Blocks) ->
    prompt_text(Blocks, []).

prompt_text([], Acc) ->
    {ok, join_blocks(lists:reverse(Acc))};
prompt_text([Block | Rest], Acc) ->
    case prompt_block(Block) of
        {ok, Text} -> prompt_text(Rest, [Text | Acc]);
        {error, Message} -> {error, Message}
    end;
prompt_text(_, _) ->
    {error, <<"prompt must be an array">>}.

prompt_block(#{<<"type">> := <<"text">>, <<"text">> := Text}) when
    is_binary(Text)
->
    {ok, Text};
prompt_block(#{<<"type">> := <<"text">>}) ->
    {error, <<"text content requires a string text field">>};
prompt_block(#{<<"type">> := <<"resource_link">>} = Block) ->
    Uri = maps:get(<<"uri">>, Block, nil),
    Name = maps:get(<<"name">>, Block, nil),
    case {Uri, Name} of
        {U, N} when is_binary(U), is_binary(N) ->
            {ok, resource_link_text(Block)};
        _ ->
            {error, <<"resource_link requires uri and name strings">>}
    end;
prompt_block(#{<<"type">> := <<"resource">>, <<"resource">> := Resource}) when
    is_map(Resource)
->
    embedded_resource_text(Resource);
prompt_block(#{<<"type">> := <<"resource">>}) ->
    {error, <<"resource content requires a resource object">>};
prompt_block(#{<<"type">> := <<"image">>} = Block) ->
    media_block_text(<<"image">>, Block);
prompt_block(#{<<"type">> := <<"audio">>} = Block) ->
    media_block_text(<<"audio">>, Block);
prompt_block(#{<<"type">> := Type}) when is_binary(Type) ->
    {error, <<"unsupported prompt content type: ", Type/binary>>};
prompt_block(_) ->
    {error, <<"invalid prompt content block">>}.

resource_link_text(Block) ->
    Parts = [
        {<<"name">>, <<"name">>},
        {<<"uri">>, <<"uri">>},
        {<<"title">>, <<"title">>},
        {<<"description">>, <<"description">>},
        {<<"mimeType">>, <<"mimeType">>}
    ],
    Rendered = [
        [Key, <<"=\"">>, Value, <<"\"">>]
     || {Key, Field} <- Parts,
        Value <- [maps:get(Field, Block, nil)],
        is_binary(Value)
    ],
    iolist_to_binary([
        <<"[resource_link ">>, lists:join(<<" ">>, Rendered), <<"]">>
    ]).

embedded_resource_text(Resource) ->
    Uri = maps:get(<<"uri">>, Resource, nil),
    Mime = maps:get(<<"mimeType">>, Resource, nil),
    case {Uri, maps:get(<<"text">>, Resource, nil)} of
        {U, Text} when is_binary(U), is_binary(Text) ->
            Attributes = resource_attributes(Resource),
            {ok,
                iolist_to_binary([
                    <<"[resource ">>,
                    lists:join(<<" ">>, Attributes),
                    <<"]\n">>,
                    Text
                ])};
        {U, _} when is_binary(U) ->
            case maps:get(<<"blob">>, Resource, nil) of
                Blob when is_binary(Blob) ->
                    Attributes = resource_attributes(Resource#{
                        <<"mimeType">> => Mime
                    }),
                    {ok,
                        iolist_to_binary([
                            <<"[resource ">>,
                            lists:join(<<" ">>, Attributes),
                            <<" blob=\"">>,
                            integer_to_binary(byte_size(Blob)),
                            <<"\" base64]">>
                        ])};
                _ ->
                    {error, <<"resource requires text or blob">>}
            end;
        _ ->
            {error, <<"resource requires a uri string">>}
    end.

media_block_text(Kind, Block) ->
    MimeType = maps:get(<<"mimeType">>, Block, nil),
    Data = maps:get(<<"data">>, Block, nil),
    case {MimeType, Data} of
        {Mime, B64} when is_binary(Mime), is_binary(B64) ->
            case valid_base64(B64) of
                true ->
                    {ok,
                        iolist_to_binary([
                            <<"[">>,
                            Kind,
                            <<" mimeType=\"">>,
                            Mime,
                            <<"\"]">>
                        ])};
                false ->
                    {error, <<Kind/binary, " data must be base64">>}
            end;
        _ ->
            {error, <<Kind/binary, " requires mimeType and data strings">>}
    end.

valid_base64(Bin) ->
    try base64:decode(Bin) of
        _Decoded -> true
    catch
        _:_ -> false
    end.

resource_attributes(Resource) ->
    Parts = [
        {<<"uri">>, <<"uri">>},
        {<<"mimeType">>, <<"mimeType">>}
    ],
    [
        [Key, <<"=\"">>, Value, <<"\"">>]
     || {Key, Field} <- Parts,
        Value <- [maps:get(Field, Resource, nil)],
        is_binary(Value)
    ].

join_blocks([]) ->
    <<>>;
join_blocks([First | Rest]) ->
    iolist_to_binary([First | [[<<"\n\n">>, Part] || Part <- Rest]]).

text_content(Text) ->
    #{<<"type">> => <<"text">>, <<"text">> => Text}.

content_block(Text) ->
    #{
        <<"type">> => <<"content">>,
        <<"content">> => text_content(Text)
    }.

diff_content(Path, NewText) ->
    #{
        <<"type">> => <<"diff">>,
        <<"path">> => Path,
        <<"newText">> => NewText
    }.

diff_content(Path, NewText, OldText) when is_binary(OldText) ->
    (diff_content(Path, NewText))#{<<"oldText">> => OldText};
diff_content(Path, NewText, _OldText) ->
    diff_content(Path, NewText).

tool_call_fields(Fields) ->
    Title = maps:get(title, Fields),
    Base = #{
        <<"title">> => Title,
        <<"name">> => maps:get(name, Fields, Title),
        <<"kind">> => maps:get(kind, Fields, <<"other">>),
        <<"rawInput">> => maps:get(raw_input, Fields, #{})
    },
    Base1 =
        case maps:get(locations, Fields, []) of
            [] -> Base;
            Locations -> Base#{<<"locations">> => Locations}
        end,
    case maps:get(meta, Fields, nil) of
        Meta when is_map(Meta) -> Base1#{<<"_meta">> => Meta};
        _ -> Base1
    end.

tool_call(Id, Status, Fields) ->
    maps:merge(Fields, #{
        <<"sessionUpdate">> => <<"tool_call">>,
        <<"toolCallId">> => Id,
        <<"status">> => Status
    }).

tool_call_update(Id, Status) ->
    tool_call_update(Id, Status, #{}).

tool_call_update(Id, Status, Fields) ->
    maps:merge(Fields, #{
        <<"sessionUpdate">> => <<"tool_call_update">>,
        <<"toolCallId">> => Id,
        <<"status">> => Status
    }).

prompt_result(end_turn) ->
    #{<<"stopReason">> => <<"end_turn">>};
prompt_result(max_tokens) ->
    #{<<"stopReason">> => <<"max_tokens">>};
prompt_result(max_turn_requests) ->
    #{<<"stopReason">> => <<"max_turn_requests">>};
prompt_result(cancelled) ->
    #{<<"stopReason">> => <<"cancelled">>};
prompt_result(refusal) ->
    #{<<"stopReason">> => <<"refusal">>}.

absolute_path(Cwd, Path) ->
    case filename:pathtype(Path) of
        absolute ->
            Path;
        _ ->
            Abs = filename:absname(Path, Cwd),
            case is_binary(Abs) of
                true -> Abs;
                false -> iolist_to_binary(Abs)
            end
    end.

map_or_empty(Map) when is_map(Map) -> Map;
map_or_empty(_) -> #{}.
