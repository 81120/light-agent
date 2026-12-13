-module(pi_dotenv).

-export([parse/1, load/0, load/1]).

-export_type([env/0]).

-type env() :: [{binary(), binary()}].

-spec parse(binary()) -> env().
-spec load() -> env().
-spec load([{atom(), term()}]) -> env().

parse(Content) ->
    Lines = binary:split(Content, <<"\n">>, [global]),
    lists:append([parse_line(Line) || Line <- Lines]).

load() ->
    load([]).

load(Opts) ->
    Path = opt(path, Opts, <<".env">>),
    case file:read_file(Path) of
        {ok, Content} -> parse(Content);
        {error, _Reason} -> []
    end.

parse_line(Line0) ->
    Line = string:trim(Line0),
    case Line =:= <<>> orelse starts_with(Line, <<"#">>) of
        true ->
            [];
        false ->
            Stripped = strip_export(Line),
            split_assignment(string:trim(Stripped))
    end.

strip_export(<<"export", Rest/binary>>) -> Rest;
strip_export(Line) -> Line.

split_assignment(Line) ->
    case binary:split(Line, <<"=">>) of
        [Key0, Value] ->
            Key = string:trim(Key0),
            case Key =:= <<>> of
                true -> [];
                false -> [{Key, strip_quotes(string:trim(Value))}]
            end;
        [_WithoutEquals] ->
            []
    end.

strip_quotes(Value) ->
    Len = byte_size(Value),
    case Len >= 2 of
        false ->
            Value;
        true ->
            First = binary_part(Value, 0, 1),
            Last = binary_part(Value, Len - 1, 1),
            SameQuotes =
                (First =:= <<"\"">> andalso Last =:= <<"\"">>) orelse
                    (First =:= <<"'">> andalso Last =:= <<"'">>),
            case SameQuotes of
                true -> binary_part(Value, 1, Len - 2);
                false -> Value
            end
    end.

starts_with(Bin, Prefix) ->
    case Bin of
        <<Prefix:(byte_size(Prefix))/binary, _/binary>> -> true;
        _ -> false
    end.

opt(Key, Opts, Default) ->
    case lists:keyfind(Key, 1, Opts) of
        {Key, Value} -> Value;
        false -> Default
    end.
