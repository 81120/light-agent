-module(baymax_acp_format).

-export([history_updates/2, tool_call_fields/3, tool_result_content/1]).

-spec history_updates([pi_message:message()], binary()) -> [map()].
-spec tool_call_fields(binary(), term(), binary()) -> map().
-spec tool_result_content(term()) -> [map()].

history_updates(Messages, Cwd) ->
    {Updates, _History} = lists:foldl(
        fun(Message, {Acc, History}) ->
            {NewUpdates, History1} = history_message(Message, Cwd, History),
            {lists:reverse(NewUpdates, Acc), History1}
        end,
        {[], #{tool_ids => #{}, next_tool => 1, next_message => 1}},
        Messages
    ),
    lists:reverse(Updates).

history_message(#{type := user, content := Parts}, _Cwd, History) ->
    {MessageId, History1} = next_message_id(History, <<"user">>),
    Updates = user_part_updates(Parts, MessageId),
    {Updates, History1};
history_message(#{type := assistant, content := Parts}, Cwd, History) ->
    {MessageId, History1} = next_message_id(History, <<"agent">>),
    {Updates, History2} = history_parts(Parts, Cwd, History1, MessageId, []),
    {Updates, History2};
history_message(#{type := tool_result} = Message, _Cwd, History) ->
    history_tool_result(Message, History);
history_message(_Message, _Cwd, History) ->
    {[], History}.

next_message_id(History, Prefix) ->
    Next = maps:get(next_message, History),
    Id = <<Prefix/binary, "_", (integer_to_binary(Next))/binary>>,
    {Id, History#{next_message := Next + 1}}.

user_part_updates(Parts, MessageId) ->
    [
        acp_updates:with_message_id(Update, MessageId)
     || Update <- [
            user_part_update(Part)
         || Part <- Parts
        ],
        Update =/= nil
    ].

user_part_update({text, Text}) when is_binary(Text), Text =/= <<>> ->
    acp_updates:user_message_chunk(Text);
user_part_update({image, Data, Mime}) when
    is_binary(Data), is_binary(Mime)
->
    media_chunk(<<"image">>, Data, Mime);
user_part_update({audio, Data, Mime}) when
    is_binary(Data), is_binary(Mime)
->
    media_chunk(<<"audio">>, Data, Mime);
user_part_update(_Part) ->
    nil.

media_chunk(Kind, Data, Mime) ->
    #{
        <<"sessionUpdate">> => <<"user_message_chunk">>,
        <<"content">> => #{
            <<"type">> => Kind,
            <<"mimeType">> => Mime,
            <<"data">> => base64:encode(Data)
        }
    }.

history_parts([], _Cwd, History, _MessageId, Acc) ->
    {lists:reverse(Acc), History};
history_parts([{thinking, Text, _} | Rest], Cwd, History, MessageId, Acc) when
    is_binary(Text), Text =/= <<>>
->
    history_parts(
        Rest,
        Cwd,
        History,
        MessageId,
        [acp_updates:agent_thought_chunk(Text, MessageId) | Acc]
    );
history_parts([{text, Text} | Rest], Cwd, History, MessageId, Acc) when
    is_binary(Text), Text =/= <<>>
->
    history_parts(
        Rest,
        Cwd,
        History,
        MessageId,
        [acp_updates:agent_message_chunk(Text, MessageId) | Acc]
    );
history_parts([{tool_call, Call} | Rest], Cwd, History, MessageId, Acc) ->
    {Update, History1} = history_tool_call(Call, Cwd, History),
    history_parts(
        Rest, Cwd, History1, MessageId, [Update | Acc]
    );
history_parts([_Other | Rest], Cwd, History, MessageId, Acc) ->
    history_parts(Rest, Cwd, History, MessageId, Acc).

history_tool_call(Call, Cwd, History) ->
    CallId = maps:get(call_id, Call, <<>>),
    ToolIds = maps:get(tool_ids, History),
    {AcpId, History1} =
        case maps:find(CallId, ToolIds) of
            {ok, Existing} ->
                {Existing, History};
            error ->
                Next = maps:get(next_tool, History),
                Id = <<
                    "tool_", (integer_to_binary(Next))/binary
                >>,
                {Id, History#{
                    tool_ids := ToolIds#{CallId => Id},
                    next_tool := Next + 1
                }}
        end,
    Name = maps:get(name, Call, <<>>),
    Args = maps:get(arguments, Call, #{}),
    Fields = tool_call_fields(Name, Args, Cwd),
    {acp_protocol:tool_call(AcpId, <<"pending">>, Fields), History1}.

history_tool_result(Message, History) ->
    CallId = maps:get(tool_call_id, Message, <<>>),
    case maps:find(CallId, maps:get(tool_ids, History)) of
        {ok, AcpId} ->
            Status = tool_result_status(Message),
            Result = #{
                parts => maps:get(content, Message, []),
                details => maps:get(details, Message, nil)
            },
            Fields = #{<<"content">> => tool_result_content(Result)},
            Update = acp_protocol:tool_call_update(AcpId, Status, Fields),
            {[Update], History};
        error ->
            {[], History}
    end.

tool_result_status(#{is_error := true}) -> <<"failed">>;
tool_result_status(_Message) -> <<"completed">>.

tool_call_fields(Name, Args, Cwd) ->
    SafeArgs =
        case is_map(Args) of
            true -> Args;
            false -> #{}
        end,
    Descriptor = #{
        title => tool_title(Name, SafeArgs),
        name => Name,
        kind => tool_kind(Name),
        raw_input => Args
    },
    Fields =
        case tool_locations(Name, SafeArgs, Cwd) of
            [] -> Descriptor;
            Locations -> Descriptor#{locations => Locations}
        end,
    acp_protocol:tool_call_fields(Fields).

tool_title(<<"read_file">>, Args) ->
    path_title(<<"Read ">>, Args, <<"Read file">>);
tool_title(<<"write_file">>, Args) ->
    path_title(<<"Write ">>, Args, <<"Write file">>);
tool_title(<<"list_files">>, Args) ->
    path_title(<<"List ">>, Args, <<"List files">>);
tool_title(<<"search_code">>, Args) ->
    case maps:get(<<"query">>, Args, nil) of
        Query when is_binary(Query), Query =/= <<>> ->
            <<"Search code: ", Query/binary>>;
        _ ->
            <<"Search code">>
    end;
tool_title(<<"bash">>, Args) ->
    case maps:get(<<"command">>, Args, nil) of
        Command when is_binary(Command), Command =/= <<>> ->
            <<"Run: ", Command/binary>>;
        _ ->
            <<"Run shell command">>
    end;
tool_title(<<"web_search">>, Args) ->
    case maps:get(<<"query">>, Args, nil) of
        Query when is_binary(Query), Query =/= <<>> ->
            <<"Search: ", Query/binary>>;
        _ ->
            <<"Web search">>
    end;
tool_title(Name, _Args) ->
    <<"Use ", Name/binary>>.

path_title(Prefix, Args, Default) ->
    case maps:get(<<"path">>, Args, nil) of
        Path when is_binary(Path), Path =/= <<>> ->
            <<Prefix/binary, Path/binary>>;
        _ ->
            Default
    end.

tool_kind(<<"read_file">>) -> <<"read">>;
tool_kind(<<"write_file">>) -> <<"edit">>;
tool_kind(<<"list_files">>) -> <<"read">>;
tool_kind(<<"search_code">>) -> <<"search">>;
tool_kind(<<"bash">>) -> <<"execute">>;
tool_kind(<<"web_search">>) -> <<"search">>;
tool_kind(_) -> <<"other">>.

tool_locations(Name, Args, Cwd) when
    Name =:= <<"read_file">>;
    Name =:= <<"write_file">>;
    Name =:= <<"list_files">>
->
    case maps:get(<<"path">>, Args, nil) of
        Path when is_binary(Path), Path =/= <<>> ->
            [#{<<"path">> => acp_protocol:absolute_path(Cwd, Path)}];
        _ ->
            []
    end;
tool_locations(_, _, _) ->
    [].

tool_result_content(Result) when is_map(Result) ->
    Details = maps:get(details, Result, nil),
    case diff_content(Details) of
        nil ->
            extra_contents(Details) ++
                parts_content(maps:get(parts, Result, []));
        Diff ->
            [Diff]
    end;
tool_result_content(_) ->
    [].

diff_content(Details) when is_map(Details) ->
    NewText = maps:get(<<"new_text">>, Details, nil),
    Path = maps:get(<<"absolute_path">>, Details, nil),
    case {Path, NewText} of
        {P, N} when is_binary(P), is_binary(N) ->
            acp_protocol:diff_content(
                P, N, maps:get(<<"old_text">>, Details, nil)
            );
        _ ->
            nil
    end;
diff_content(_) ->
    nil.

extra_contents(Details) when is_map(Details) ->
    [
        Content
     || Content <- [
            terminal_content(Details),
            session_content(Details)
        ],
        Content =/= nil
    ];
extra_contents(_) ->
    [].

session_content(Details) when is_map(Details) ->
    case maps:get(<<"subagent_session_id">>, Details, nil) of
        Id when is_binary(Id), Id =/= <<>> ->
            acp_updates:session_content(Id);
        _ ->
            nil
    end;
session_content(_) ->
    nil.

terminal_content(Details) when is_map(Details) ->
    case maps:get(<<"terminal_id">>, Details, nil) of
        Id when is_binary(Id), Id =/= <<>> ->
            acp_updates:terminal_content(Id);
        _ ->
            nil
    end;
terminal_content(_) ->
    nil.

parts_content(Parts) when is_list(Parts) ->
    [
        acp_protocol:content_block(Text)
     || {text, Text} <- Parts, is_binary(Text)
    ];
parts_content(_) ->
    [].
