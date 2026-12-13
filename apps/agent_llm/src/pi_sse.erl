-module(pi_sse).

-export([new/0, feed/2]).

-export_type([sse/0]).

-type sse() :: #{remainder := binary()}.

-spec new() -> sse().
-spec feed(sse(), binary()) -> {[binary()], sse()}.

new() ->
    #{remainder => <<>>}.

feed(#{remainder := Remainder} = Sse, Data) ->
    Parts = binary:split(<<Remainder/binary, Data/binary>>, <<"\n">>, [global]),
    {Lines, [Last]} = lists:split(length(Parts) - 1, Parts),
    {Lines, Sse#{remainder := Last}}.
