-module(pi_signal).

-export([create/0, abort/1, aborted/1]).

-export_type([signal/0]).

-type signal() :: #{ref := atomics:atomics_ref()}.

-spec create() -> signal().
-spec abort(signal()) -> ok.
-spec aborted(signal()) -> boolean().

create() ->
    #{ref => atomics:new(1, [])}.

abort(#{ref := Ref}) ->
    atomics:put(Ref, 1, 1),
    ok.

aborted(#{ref := Ref}) ->
    atomics:get(Ref, 1) =/= 0.
