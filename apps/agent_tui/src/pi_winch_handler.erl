-module(pi_winch_handler).

-export([init/1, handle_event/2, handle_call/3]).

init(Pid) ->
    {ok, Pid}.

handle_event({sigwinch, _}, Pid) ->
    erlang:send(Pid, sigwinch),
    {ok, Pid};
handle_event(_Event, Pid) ->
    {ok, Pid}.

handle_call(_Msg, _From, Pid) ->
    {ok, ok, Pid}.
