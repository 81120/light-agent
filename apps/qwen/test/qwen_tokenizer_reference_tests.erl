-module(qwen_tokenizer_reference_tests).

-include_lib("eunit/include/eunit.hrl").

reference_test() ->
    Repo = <<"Qwen/Qwen3-Embedding-0.6B">>,
    Path = "apps/qwen/test/tokenizer_reference.json",
    case qwen_hub:locate(Repo, [<<"tokenizer.json">>]) of
        {ok, Dir} ->
            Tok = qwen_tokenizer:load(filename:join(Dir, <<"tokenizer.json">>)),
            {ok, Bin} = file:read_file(Path),
            Cases = json:decode(Bin),
            {Failed, RoundtripFailed} =
                maps:fold(
                    fun(Text, Expected, {F, Rt}) ->
                        Actual = qwen_tokenizer:encode(Tok, Text),
                        F1 =
                            case Actual =:= Expected of
                                true -> F;
                                false -> F + 1
                            end,
                        Decoded = qwen_tokenizer:decode(
                            Tok,
                            qwen_tokenizer:encode(Tok, Text, [{add_eos, false}])
                        ),
                        Rt1 =
                            case Decoded =:= qwen_tokenizer:nfc(Text) of
                                true -> Rt;
                                false -> Rt + 1
                            end,
                        {F1, Rt1}
                    end,
                    {0, 0},
                    Cases
                ),
            ?assertEqual({0, 0}, {Failed, RoundtripFailed});
        {error, _} ->
            ?assert(true)
    end.
