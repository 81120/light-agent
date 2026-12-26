-module(baymax_tools).

-export([system_prompt/0, with_web_search/1, build_local/1]).

-spec system_prompt() -> binary().
-spec with_web_search([pi_tool:tool()]) -> [pi_tool:tool()].
-spec build_local(nil | binary()) -> [pi_tool:tool()].

system_prompt() ->
    <<"You are Baymax, the user's smart personal agent. ",
        "You help with questions, planning, files, and shell tasks using your ",
        "tools. Keep answers concise and use markdown. When asked who you are, ",
        "say you are Baymax.">>.

with_web_search(Tools) ->
    case baymax_config:get_config([<<"TAVILY_API_KEY">>]) of
        ApiKey when is_binary(ApiKey), ApiKey =/= <<>> ->
            Tools ++ [baymax_web_search:create(ApiKey)];
        _ ->
            Tools
    end.

build_local(Cwd) ->
    with_web_search(pi_builtin_tools:create(Cwd)).
