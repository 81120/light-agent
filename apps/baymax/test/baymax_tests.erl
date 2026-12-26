-module(baymax_tests).

-include_lib("eunit/include/eunit.hrl").

contains(Bin, Sub) ->
    binary:match(Bin, Sub) =/= nomatch.

config_unset_test() ->
    ?assertEqual(
        nil, baymax_config:get_config([<<"BAYMAX_TEST_UNSET_VARIABLE">>])
    ).

web_search_format_test() ->
    Response = #{
        <<"query">> => <<"ocaml">>,
        <<"answer">> => <<"OCaml is a functional programming language.">>,
        <<"results">> => [
            #{
                <<"title">> => <<"OCaml.org">>,
                <<"url">> => <<"https://ocaml.org">>,
                <<"content">> => <<"The official OCaml website.">>
            },
            #{
                <<"title">> => <<"Reference manual">>,
                <<"url">> => <<"https://v2.ocaml.org/manual/">>,
                <<"content">> => <<"The OCaml reference manual.">>
            }
        ]
    },
    Text = baymax_web_search:format_response(Response),
    ?assert(
        contains(
            Text, <<"Answer: OCaml is a functional programming language.">>
        )
    ),
    ?assert(contains(Text, <<"1. OCaml.org">>)),
    ?assert(contains(Text, <<"https://ocaml.org">>)),
    ?assert(contains(Text, <<"2. Reference manual">>)),
    ?assertEqual(nil, baymax_web_search:format_response(<<"oops">>)),
    ?assertEqual(
        <<"(no results)">>,
        baymax_web_search:format_response(#{<<"results">> => []})
    ),
    Long = binary:copy(<<"x">>, 2000),
    Truncated = baymax_web_search:format_response(
        #{
            <<"results">> => [
                #{
                    <<"title">> => <<"t">>,
                    <<"url">> => <<"u">>,
                    <<"content">> => Long
                }
            ]
        }
    ),
    ?assert(contains(Truncated, <<"...">>)).

web_search_create_test() ->
    Tool = baymax_web_search:create(<<"tvly-test">>),
    ?assertEqual(<<"web_search">>, maps:get(name, Tool)).
