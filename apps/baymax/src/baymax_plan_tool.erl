-module(baymax_plan_tool).

-export([create/1]).

-spec create(map()) -> pi_tool:tool().

create(Bridge) ->
    pi_tool:build(
        <<"update_plan">>,
        <<"Report or update the current task plan to the user through ACP. ",
            "Provide entries as a checklist or markdown as a plan document.">>,
        schema(),
        fun(Context) ->
            execute(
                Bridge,
                maps:get(args, Context),
                maps:get(signal, Context)
            )
        end,
        [{label, <<"Update plan">>}]
    ).

schema() ->
    Entry =
        #{
            <<"type">> => <<"object">>,
            <<"properties">> => #{
                <<"content">> => #{<<"type">> => <<"string">>},
                <<"priority">> => #{
                    <<"type">> => <<"string">>,
                    <<"enum">> => [<<"high">>, <<"medium">>, <<"low">>]
                },
                <<"status">> => #{
                    <<"type">> => <<"string">>,
                    <<"enum">> => [
                        <<"pending">>,
                        <<"in_progress">>,
                        <<"completed">>
                    ]
                }
            },
            <<"required">> => [<<"content">>, <<"priority">>, <<"status">>]
        },
    #{
        <<"type">> => <<"object">>,
        <<"properties">> => #{
            <<"plan_id">> => #{<<"type">> => <<"string">>},
            <<"entries">> => #{
                <<"type">> => <<"array">>,
                <<"items">> => Entry
            },
            <<"markdown">> => #{<<"type">> => <<"string">>}
        }
    }.

execute(Bridge, Args, Signal) ->
    case pi_signal:aborted(Signal) of
        true ->
            tool_error(<<"Operation aborted">>);
        false ->
            Caps = maps:get(client_caps, Bridge),
            PlanId = plan_id(Args),
            case maps:get(<<"markdown">>, Args, nil) of
                Markdown when is_binary(Markdown), Markdown =/= <<>> ->
                    update_markdown(Bridge, PlanId, Markdown, Caps);
                _ ->
                    update_entries(
                        Bridge,
                        PlanId,
                        maps:get(<<"entries">>, Args, nil),
                        Caps
                    )
            end
    end.

plan_id(Args) ->
    case maps:get(<<"plan_id">>, Args, nil) of
        Id when is_binary(Id), Id =/= <<>> -> Id;
        _ -> <<"main">>
    end.

update_markdown(Bridge, PlanId, Markdown, Caps) ->
    case maps:get(plan, Caps, false) of
        false ->
            tool_error(<<"Client does not support identified markdown plans">>);
        true ->
            Plan = #{
                <<"type">> => <<"markdown">>,
                <<"content">> => Markdown
            },
            send_plan(Bridge, acp_updates:plan_update(PlanId, Plan))
    end.

update_entries(_Bridge, _PlanId, nil, _Caps) ->
    tool_error(<<"entries or markdown is required">>);
update_entries(Bridge, PlanId, Entries, Caps) when is_list(Entries) ->
    case normalize_entries(Entries, []) of
        {ok, Normalized} ->
            Update =
                case maps:get(plan, Caps, false) of
                    true ->
                        acp_updates:plan_update(PlanId, #{
                            <<"type">> => <<"items">>,
                            <<"entries">> => Normalized
                        });
                    false ->
                        acp_updates:plan_update(Normalized)
                end,
            send_plan(Bridge, Update);
        {error, Message} ->
            tool_error(Message)
    end;
update_entries(_Bridge, _PlanId, _Entries, _Caps) ->
    tool_error(<<"entries must be an array">>).

normalize_entries([], Acc) ->
    {ok, lists:reverse(Acc)};
normalize_entries([Entry | Rest], Acc) when is_map(Entry) ->
    Content = maps:get(<<"content">>, Entry, nil),
    Priority = maps:get(<<"priority">>, Entry, nil),
    Status = maps:get(<<"status">>, Entry, nil),
    case {Content, Priority, Status} of
        {C, P, S} when
            is_binary(C), C =/= <<>>, is_binary(P), is_binary(S)
        ->
            Normalized = #{
                <<"content">> => C,
                <<"priority">> => P,
                <<"status">> => S
            },
            normalize_entries(Rest, [Normalized | Acc]);
        _ ->
            {error, <<"each entry requires content, priority and status">>}
    end;
normalize_entries(_, _Acc) ->
    {error, <<"entries must be objects">>}.

send_plan(Bridge, Update) ->
    acp:session_update(
        maps:get(conn, Bridge),
        maps:get(session_id, Bridge),
        Update
    ),
    pi_tool:text(<<"Plan updated">>).

tool_error(Message) ->
    pi_tool:text(Message, [{is_error, true}]).
