-module(pi_builtin_tools).

-export([create/0, create/1]).

-spec create() -> [pi_tool:tool()].
-spec create(nil | binary()) -> [pi_tool:tool()].

create() ->
    create(nil).

create(Cwd) ->
    [
        pi_read_file:create(Cwd),
        pi_write_file:create(Cwd),
        pi_list_files:create(Cwd),
        pi_search_code:create(Cwd),
        pi_bash:create(Cwd)
    ].
