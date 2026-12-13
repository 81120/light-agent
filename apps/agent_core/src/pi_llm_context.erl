-module(pi_llm_context).

-export([new/2]).

-export_type([context/0]).

-type context() :: #{
    messages := [pi_message:message()],
    tools := [pi_tool:tool()]
}.

-spec new([pi_message:message()], [pi_tool:tool()]) -> context().

new(Messages, Tools) ->
    #{messages => Messages, tools => Tools}.
