-module(pi_task).

-export([start_link/1]).

-spec start_link(fun(() -> any())) -> {ok, pid()}.

start_link(Fun) when is_function(Fun, 0) ->
    Pid = proc_lib:spawn_link(Fun),
    {ok, Pid}.
