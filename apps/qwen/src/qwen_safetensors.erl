-module(qwen_safetensors).

-export([header/1, load_raw/1]).

-spec header(binary()) -> map().
-spec load_raw(binary()) -> map().

header(Path) ->
    {ok, Bin} = file:read_file(Path),
    <<N:64/little, Rest/binary>> = Bin,
    <<HeaderBin:N/binary, _Body/binary>> = Rest,
    Json = maps:remove(<<"__metadata__">>, json:decode(HeaderBin)),
    maps:map(
        fun(_Name, Meta) ->
            #{
                dtype => maps:get(<<"dtype">>, Meta),
                shape => maps:get(<<"shape">>, Meta),
                data_offsets => list_to_tuple(
                    maps:get(<<"data_offsets">>, Meta)
                )
            }
        end,
        Json
    ).

load_raw(Path) ->
    {ok, Bin} = file:read_file(Path),
    <<N:64/little, Rest/binary>> = Bin,
    <<HeaderBin:N/binary, Body/binary>> = Rest,
    Json = maps:remove(<<"__metadata__">>, json:decode(HeaderBin)),
    maps:map(
        fun(_Name, Meta) ->
            case maps:get(<<"data_offsets">>, Meta) of
                [Start, Stop] when is_integer(Start), is_integer(Stop) ->
                    #{
                        dtype => maps:get(<<"dtype">>, Meta),
                        shape => maps:get(<<"shape">>, Meta),
                        data => binary_part(Body, Start, Stop - Start)
                    };
                _ ->
                    erlang:error({invalid_data_offsets, Meta})
            end
        end,
        Json
    ).
