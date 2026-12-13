-module(baymax_config).

-export([get_config/1, make_provider/0]).

-spec get_config([binary()]) -> binary() | nil.
-spec make_provider() -> {pi_model:model(), pi_openai:provider()}.

get_config(Names) ->
    Env = pi_dotenv:load(),
    find_value(Names, Env).

find_value([], _Env) ->
    nil;
find_value([Name | Rest], Env) ->
    case os:getenv(binary_to_list(Name)) of
        false ->
            case lists:keyfind(Name, 1, Env) of
                {_Name, Value} -> Value;
                false -> find_value(Rest, Env)
            end;
        Value ->
            list_to_binary(Value)
    end.

make_provider() ->
    ModelId = default(
        get_config([<<"MODEL">>, <<"PI_MODEL">>]), <<"gpt-4.1-mini">>
    ),
    BaseUrl = default(
        get_config([<<"BASE_URL">>, <<"OPENAI_BASE_URL">>]),
        <<"https://api.openai.com/v1">>
    ),
    Model =
        #{
            model_id => ModelId,
            model_name => ModelId,
            provider => <<"openai">>,
            api => <<"openai">>,
            base_url => BaseUrl,
            context_window => 128000,
            max_tokens => 8192
        },
    StreamFn =
        pi_openai:create(
            [
                {base_url, BaseUrl},
                {api_key, get_config([<<"API_KEY">>, <<"OPENAI_API_KEY">>])}
            ]
        ),
    {Model, StreamFn}.

default(nil, Default) -> Default;
default(Value, _Default) -> Value.
