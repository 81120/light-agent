-module(pi_model).

-export([default/0, new/1]).

-export_type([model/0]).

-type model() :: #{
    model_id := binary(),
    model_name := binary(),
    provider := binary(),
    api := binary(),
    base_url := binary(),
    context_window := non_neg_integer(),
    max_tokens := non_neg_integer()
}.

-spec default() -> model().

default() ->
    #{
        model_id => <<"unknown">>,
        model_name => <<"unknown">>,
        provider => <<"unknown">>,
        api => <<"unknown">>,
        base_url => <<>>,
        context_window => 0,
        max_tokens => 0
    }.

-spec new([{atom(), term()}]) -> model().

new(Opts) ->
    #{
        model_id => opt(model_id, Opts, <<"unknown">>),
        model_name => opt(model_name, Opts, <<"unknown">>),
        provider => opt(provider, Opts, <<"unknown">>),
        api => opt(api, Opts, <<"unknown">>),
        base_url => opt(base_url, Opts, <<>>),
        context_window => opt(context_window, Opts, 0),
        max_tokens => opt(max_tokens, Opts, 0)
    }.

opt(Key, Opts, Default) ->
    case lists:keyfind(Key, 1, Opts) of
        {Key, Value} -> Value;
        false -> Default
    end.
