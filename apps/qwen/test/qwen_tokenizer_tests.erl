-module(qwen_tokenizer_tests).

-include_lib("eunit/include/eunit.hrl").

tiny() ->
    qwen_tokenizer:make(
        [
            {<<"a">>, 0},
            {<<"b">>, 1},
            {<<"c">>, 2},
            {<<"ab">>, 3},
            {<<"Ġ"/utf8>>, 4},
            {<<"Ġa"/utf8>>, 5},
            {<<"H">>, 6},
            {<<"e">>, 7}
        ],
        [{<<"a">>, <<"b">>}, {<<"Ġ"/utf8>>, <<"a">>}],
        [{<<"<|im_start|>">>, 100}, {<<"<|im_end|>">>, 101}],
        101
    ).

byte_level_test() ->
    ?assertEqual(<<"Ġ"/utf8>>, qwen_tokenizer:byte_level(<<" ">>)),
    ?assertEqual(<<"Ċ"/utf8>>, qwen_tokenizer:byte_level(<<"\n">>)),
    ?assertEqual(<<"Ã¿"/utf8>>, qwen_tokenizer:byte_level(<<"ÿ"/utf8>>)),
    ?assertEqual(<<"âĤ¬"/utf8>>, qwen_tokenizer:byte_level(<<"€"/utf8>>)),
    ?assertEqual(<<"âĢĻ"/utf8>>, qwen_tokenizer:byte_level(<<"’"/utf8>>)).

pretokenize_test() ->
    ?assertEqual(
        [<<"Hello">>, <<" world">>],
        qwen_tokenizer:pretokenize(<<"Hello world">>)
    ),
    ?assertEqual(
        [<<"Hello">>, <<" ">>, <<" world">>],
        qwen_tokenizer:pretokenize(<<"Hello  world">>)
    ),
    ?assertEqual(
        [<<" ">>, <<" Hello">>], qwen_tokenizer:pretokenize(<<"  Hello">>)
    ),
    ?assertEqual(
        [<<"don">>, <<"'t">>], qwen_tokenizer:pretokenize(<<"don't">>)
    ),
    ?assertEqual(
        [<<"1">>, <<"2">>, <<"3">>, <<"4">>, <<"5">>],
        qwen_tokenizer:pretokenize(<<"12345">>)
    ),
    ?assertEqual(
        [<<"Hello">>, <<"\n\n">>, <<"world">>],
        qwen_tokenizer:pretokenize(<<"Hello\n\nworld">>)
    ),
    ?assertEqual(
        [<<"Hello">>, <<"\n \n">>, <<"world">>],
        qwen_tokenizer:pretokenize(<<"Hello\n \nworld">>)
    ),
    ?assertEqual(
        [<<"x">>, <<" ">>, <<"5">>], qwen_tokenizer:pretokenize(<<"x 5">>)
    ),
    ?assertEqual([<<"世界"/utf8>>], qwen_tokenizer:pretokenize(<<"世界"/utf8>>)).

encode_test() ->
    T = tiny(),
    ?assertEqual(
        [3, 2], qwen_tokenizer:encode(T, <<"abc">>, [{add_eos, false}])
    ),
    ?assertEqual(
        [0, 5], qwen_tokenizer:encode(T, <<"a a">>, [{add_eos, false}])
    ),
    ?assertEqual(
        [0, 100, 1],
        qwen_tokenizer:encode(T, <<"a<|im_start|>b">>, [{add_eos, false}])
    ),
    ?assertEqual([0, 101], qwen_tokenizer:encode(T, <<"a">>)),
    ?assertEqual([0], qwen_tokenizer:encode(T, <<"a">>, [{max_length, 1}])).

nfc_test() ->
    ?assertEqual(<<"é"/utf8>>, qwen_tokenizer:nfc(<<"é"/utf8>>)),
    ?assertEqual(<<"café"/utf8>>, qwen_tokenizer:nfc(<<"cafe", 16#CC, 16#81>>)).

roundtrip_test() ->
    T = tiny(),
    Ids = qwen_tokenizer:encode(T, <<"a<|im_end|>b">>, [{add_eos, false}]),
    ?assertEqual([0, 101, 1], Ids),
    ?assertEqual(<<"a<|im_end|>b">>, qwen_tokenizer:decode(T, Ids)).
