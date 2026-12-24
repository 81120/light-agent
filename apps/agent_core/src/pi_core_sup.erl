-module(pi_core_sup).

-behaviour(supervisor).

-export([start_link/0, start_task/1, init/1]).

-spec start_link() -> supervisor:startlink_ret().
-spec start_task(fun(() -> any())) -> {ok, pid()} | {error, term()}.
-spec init([]) -> {ok, {supervisor:sup_flags(), [supervisor:child_spec()]}}.

start_link() ->
    supervisor:start_link({local, agent_core_task_sup}, ?MODULE, []).

start_task(Fun) when is_function(Fun, 0) ->
    Spec = {
        make_ref(), {pi_task, start_link, [Fun]}, temporary, 5000, worker, [
            pi_task
        ]
    },
    case supervisor:start_child(agent_core_task_sup, Spec) of
        {ok, Pid} when is_pid(Pid) -> {ok, Pid};
        {ok, Pid, _Info} when is_pid(Pid) -> {ok, Pid};
        {error, Reason} -> {error, Reason}
    end.

init([]) ->
    {ok, {{one_for_one, 1, 5}, []}}.
