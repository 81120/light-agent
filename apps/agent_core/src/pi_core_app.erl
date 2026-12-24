-module(pi_core_app).

-behaviour(application).

-export([start/2, stop/1]).

-spec start(term(), term()) -> {ok, pid()} | {error, term()}.
-spec stop(term()) -> ok.

start(_Type, _Args) ->
    case pi_core_sup:start_link() of
        ignore -> {error, ignore};
        Result -> Result
    end.

stop(_State) ->
    ok.
