-module(pi_usage).

-export([empty/0]).

-export_type([usage/0]).

-type usage() :: #{
    input_tokens := non_neg_integer(),
    output_tokens := non_neg_integer(),
    cache_read_tokens := non_neg_integer(),
    cache_write_tokens := non_neg_integer(),
    reasoning_tokens := non_neg_integer() | nil,
    total_tokens := non_neg_integer(),
    cost_usd := float()
}.

-spec empty() -> usage().

empty() ->
    #{
        input_tokens => 0,
        output_tokens => 0,
        cache_read_tokens => 0,
        cache_write_tokens => 0,
        reasoning_tokens => nil,
        total_tokens => 0,
        cost_usd => 0.0
    }.
