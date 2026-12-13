-module(qwen_safetensors_tests).

-include_lib("eunit/include/eunit.hrl").

build_file(Tensors) ->
    {Header, Body} =
        lists:foldl(
            fun({Name, Dtype, Shape, Data}, {H, B}) ->
                Start = byte_size(B),
                N = byte_size(Data),
                Meta = #{
                    <<"dtype">> => Dtype,
                    <<"shape">> => Shape,
                    <<"data_offsets">> => [Start, Start + N]
                },
                {[{Name, Meta} | H], <<B/binary, Data/binary>>}
            end,
            {[], <<>>},
            Tensors
        ),
    HeaderBin = iolist_to_binary(json:encode(maps:from_list(Header))),
    N = byte_size(HeaderBin),
    Path = filename:join(
        tmp_dir(), "st-" ++ integer_to_list(erlang:unique_integer([positive]))
    ),
    ok = file:write_file(Path, <<N:64/little, HeaderBin/binary, Body/binary>>),
    Path.

tmp_dir() -> "/tmp".

header_test() ->
    F32 =
        <<1.0:32/little-float, 2.0:32/little-float, 3.0:32/little-float,
            4.0:32/little-float>>,
    Path = build_file([{<<"weight">>, <<"F32">>, [2, 2], F32}]),
    Header = qwen_safetensors:header(Path),
    file:delete(Path),
    ?assertEqual(
        #{dtype => <<"F32">>, shape => [2, 2], data_offsets => {0, 16}},
        maps:get(<<"weight">>, Header)
    ).

load_raw_test() ->
    F32 =
        <<1.0:32/little-float, 2.0:32/little-float, 3.0:32/little-float,
            4.0:32/little-float>>,
    I32 = <<1:32/little-signed, 2:32/little-signed, 3:32/little-signed>>,
    Path = build_file([
        {<<"f32">>, <<"F32">>, [2, 2], F32},
        {<<"i32">>, <<"I32">>, [1, 3], I32}
    ]),
    Tensors = qwen_safetensors:load_raw(Path),
    file:delete(Path),
    ?assertEqual(<<"F32">>, maps:get(dtype, maps:get(<<"f32">>, Tensors))),
    ?assertEqual([2, 2], maps:get(shape, maps:get(<<"f32">>, Tensors))),
    ?assertEqual(16, byte_size(maps:get(data, maps:get(<<"f32">>, Tensors)))),
    ?assertEqual([1, 3], maps:get(shape, maps:get(<<"i32">>, Tensors))),
    ?assertEqual(12, byte_size(maps:get(data, maps:get(<<"i32">>, Tensors)))).

empty_dims_test() ->
    Path = build_file([{<<"empty">>, <<"F32">>, [0], <<>>}]),
    Tensors = qwen_safetensors:load_raw(Path),
    file:delete(Path),
    ?assertEqual([0], maps:get(shape, maps:get(<<"empty">>, Tensors))),
    ?assertEqual(<<>>, maps:get(data, maps:get(<<"empty">>, Tensors))).
