-module(baymax).

-export([main/1, version/0]).

-define(VERSION, <<"0.1.0">>).

-spec main([string()]) -> ok | no_return().
-spec version() -> binary().

version() ->
    ?VERSION.

main([]) ->
    run();
main(["--acp"]) ->
    run();
main(["acp"]) ->
    run();
main(_Args) ->
    io:format(standard_error, "usage: baymax [--acp|acp]~n", []),
    erlang:halt(2).

run() ->
    acp:run(#{
        handler => baymax_acp_handler,
        handler_opts => #{
            store_dir => baymax_session_store:default_dir()
        },
        setup => fun start_app/0
    }).

start_app() ->
    {ok, _} = application:ensure_all_started(baymax),
    ok.
