-module(baymax_ask_user).

-export([create/1]).

-spec create(map()) -> pi_tool:tool().

create(Bridge) ->
    pi_tool:build(
        <<"ask_user">>,
        <<"Ask the user a structured question through the ACP client elicitation UI. ",
            "Use this when a decision or missing detail blocks progress.">>,
        pi_schema:obj(
            [
                {<<"question">>,
                    pi_schema:str([
                        {description, <<"Question to ask the user">>}
                    ])},
                {<<"choices">>, #{
                    <<"type">> => <<"array">>,
                    <<"description">> =>
                        <<"Optional allowed answers as a list of strings">>,
                    <<"items">> => #{<<"type">> => <<"string">>}
                }}
            ],
            [{required, [<<"question">>]}]
        ),
        fun(Context) ->
            execute(
                Bridge,
                maps:get(args, Context),
                maps:get(signal, Context)
            )
        end,
        [{label, <<"Ask user">>}]
    ).

execute(Bridge, Args, Signal) ->
    Question = pi_tool_helpers:string_arg(Args, <<"question">>),
    Choices = normalize_choices(maps:get(<<"choices">>, Args, [])),
    case {Question, Choices} of
        {<<>>, _} ->
            tool_error(<<"question is required">>);
        {_, {error, Message}} ->
            tool_error(Message);
        {_, {ok, ChoicesList}} ->
            case pi_signal:aborted(Signal) of
                true ->
                    tool_error(<<"Operation aborted">>);
                false ->
                    elicitation_request(
                        Bridge, Question, ChoicesList, Signal
                    )
            end
    end.

normalize_choices(Choices) when is_list(Choices) ->
    case lists:all(fun is_binary/1, Choices) of
        true -> {ok, Choices};
        false -> {error, <<"choices must be strings">>}
    end;
normalize_choices(_) ->
    {error, <<"choices must be an array">>}.

elicitation_request(Bridge, Question, Choices, Signal) ->
    Schema = requested_schema(Choices),
    Params = acp_updates:elicitation_form_params(
        maps:get(session_id, Bridge), Question, Schema
    ),
    case
        acp:call_client(
            maps:get(conn, Bridge),
            maps:get(session_id, Bridge),
            <<"elicitation/create">>,
            Params,
            300000
        )
    of
        {ok, #{<<"action">> := <<"accept">>} = Result} ->
            case pi_signal:aborted(Signal) of
                true ->
                    tool_error(<<"Operation aborted">>);
                false ->
                    Answer = accepted_text(Result),
                    pi_tool:text(
                        Answer,
                        [{details, #{<<"elicitation">> => <<"accept">>}}]
                    )
            end;
        {ok, #{<<"action">> := <<"decline">>}} ->
            tool_error(<<"User declined to answer">>);
        {ok, #{<<"action">> := <<"cancel">>}} ->
            tool_error(<<"User cancelled the question">>);
        {ok, _} ->
            tool_error(<<"Invalid response from elicitation/create">>);
        {error, cancelled} ->
            tool_error(<<"Operation aborted">>);
        {error, Error} ->
            tool_error(
                <<"Elicitation failed: ",
                    (baymax_acp_tools:format_error(Error))/binary>>
            )
    end.

requested_schema([]) ->
    #{
        <<"type">> => <<"object">>,
        <<"properties">> => #{
            <<"answer">> => #{<<"type">> => <<"string">>}
        },
        <<"required">> => [<<"answer">>]
    };
requested_schema(Choices) ->
    #{
        <<"type">> => <<"object">>,
        <<"properties">> => #{
            <<"answer">> => #{
                <<"type">> => <<"string">>,
                <<"enum">> => Choices
            }
        },
        <<"required">> => [<<"answer">>]
    }.

accepted_text(#{<<"content">> := Content}) when is_map(Content) ->
    case maps:get(<<"answer">>, Content, nil) of
        Answer when is_binary(Answer) -> Answer;
        _ -> json_text(Content)
    end;
accepted_text(_) ->
    <<"Accepted">>.

json_text(Map) ->
    iolist_to_binary(json:encode(Map)).

tool_error(Message) ->
    pi_tool:text(Message, [{is_error, true}]).
