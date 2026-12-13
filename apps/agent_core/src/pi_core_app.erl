-module(pi_core_app).

-behaviour(application).

-export([start/2, stop/1]).

-spec start(term(), term()) -> {ok, pid()} | {error, term()}.
-spec stop(term()) -> ok.

start(_Type, _Args) ->
    pi_core_sup:start_link().

stop(_State) ->
    ok.
