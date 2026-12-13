-module(pi_tool_helpers).

-export([string_arg/2, int_arg/3, resolve/2]).

-spec string_arg(map(), binary()) -> binary().
-spec int_arg(map(), binary(), integer()) -> integer().
-spec resolve(nil | binary(), binary()) -> binary().

string_arg(Args, Name) ->
    case maps:find(Name, Args) of
        {ok, Value} when is_binary(Value) ->
            Value;
        {ok, _Value} ->
            erlang:error(<<"argument must be a string: ", Name/binary>>);
        error ->
            erlang:error(<<"missing required argument: ", Name/binary>>)
    end.

int_arg(Args, Name, Default) ->
    case maps:find(Name, Args) of
        {ok, Value} when is_integer(Value) -> Value;
        {ok, Value} when is_float(Value) -> trunc(Value);
        _Other -> Default
    end.

resolve(Cwd, Path) ->
    case Cwd =/= nil andalso filename:pathtype(Path) =:= relative of
        true -> filename:join(Cwd, Path);
        false -> Path
    end.
