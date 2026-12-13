-module(pi_default_winch_handler).

-export([init/1, handle_event/2, handle_call/3]).

init(_Args) ->
    {ok, nil}.

handle_event(_Event, State) ->
    {ok, State}.

handle_call(_Msg, _From, State) ->
    {ok, ok, State}.
