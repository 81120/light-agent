-module(pi_schema).

-export([obj/1, obj/2, str/0, str/1, int/0, int/1]).

-type schema() :: map().
-export_type([schema/0]).

-spec obj([{binary(), schema()}]) -> schema().
-spec obj([{binary(), schema()}], [{atom(), term()}]) -> schema().
-spec str() -> schema().
-spec str([{atom(), term()}]) -> schema().
-spec int() -> schema().
-spec int([{atom(), term()}]) -> schema().

obj(Fields) ->
    obj(Fields, []).

obj(Fields, Opts) ->
    Base = #{
        <<"type">> => <<"object">>, <<"properties">> => maps:from_list(Fields)
    },
    case opt(required, Opts) of
        undefined -> Base;
        [] -> Base;
        Required -> Base#{<<"required">> => Required}
    end.

str() ->
    str([]).

str(Opts) ->
    Base = base(#{<<"type">> => <<"string">>}, Opts),
    case opt(enum, Opts) of
        undefined -> Base;
        Enum -> Base#{<<"enum">> => Enum}
    end.

int() ->
    int([]).

int(Opts) ->
    base(#{<<"type">> => <<"integer">>}, Opts).

base(Schema, Opts) ->
    case opt(description, Opts) of
        undefined -> Schema;
        Description -> Schema#{<<"description">> => Description}
    end.

opt(Key, Opts) ->
    case lists:keyfind(Key, 1, Opts) of
        {Key, Value} -> Value;
        false -> undefined
    end.
