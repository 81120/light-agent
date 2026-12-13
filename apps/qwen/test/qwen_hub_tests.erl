-module(qwen_hub_tests).

-include_lib("eunit/include/eunit.hrl").

root(Name) ->
    list_to_binary(
        filename:join(
            "/tmp",
            "hub-test-" ++ integer_to_list(erlang:unique_integer([positive])) ++
                "-" ++ Name
        )
    ).

make_snapshot(Root, Repo, Commit, Files, Ref) ->
    Dir = filename:join(Root, <<"models--", Repo/binary>>),
    lists:foreach(
        fun({Name, Content}) ->
            BlobDir = filename:join(Dir, <<"blobs">>),
            filelib:ensure_dir(filename:join(BlobDir, <<"x">>)),
            BlobPath = filename:join(BlobDir, <<"sha256-", Name/binary>>),
            ok = file:write_file(BlobPath, Content),
            Snap = filename:join([Dir, <<"snapshots">>, Commit]),
            SnapFile = filename:join(Snap, Name),
            filelib:ensure_dir(SnapFile),
            Target = <<"../../blobs/sha256-", Name/binary>>,
            file:delete(SnapFile),
            ok = file:make_symlink(Target, SnapFile)
        end,
        Files
    ),
    case Ref of
        true ->
            RefsDir = filename:join(Dir, <<"refs">>),
            filelib:ensure_dir(filename:join(RefsDir, <<"main">>)),
            ok = file:write_file(filename:join(RefsDir, <<"main">>), Commit);
        false ->
            ok
    end,
    Dir.

with_cache_root(Root, Fun) ->
    Old = os:getenv("HF_HUB_CACHE"),
    os:putenv("HF_HUB_CACHE", binary_to_list(Root)),
    try
        Fun()
    after
        case Old of
            false -> os:unsetenv("HF_HUB_CACHE");
            _ -> os:putenv("HF_HUB_CACHE", Old)
        end
    end.

cleanup(Root) ->
    file:del_dir_r(Root).

cache_dirname_test() ->
    ?assertEqual(
        <<"models--Qwen--Qwen3-Embedding-0.6B">>,
        qwen_hub:cache_dirname(<<"Qwen/Qwen3-Embedding-0.6B">>)
    ).

cache_root_env_test() ->
    with_cache_root(<<"/tmp/hub-x">>, fun() ->
        ?assertEqual(<<"/tmp/hub-x">>, qwen_hub:cache_root())
    end).

snapshot_prefers_ref_test() ->
    Root = root("ref"),
    make_snapshot(
        Root, <<"Org--Name">>, <<"aaa">>, [{<<"a.txt">>, <<"A">>}], true
    ),
    make_snapshot(
        Root, <<"Org--Name">>, <<"bbb">>, [{<<"b.txt">>, <<"B">>}], false
    ),
    with_cache_root(Root, fun() ->
        {ok, Path} = qwen_hub:snapshot(<<"Org/Name">>),
        ?assertEqual(<<"aaa">>, filename:basename(Path)),
        ?assertEqual(
            {ok, <<"A">>}, file:read_file(filename:join(Path, <<"a.txt">>))
        )
    end),
    cleanup(Root).

snapshot_falls_back_test() ->
    Root = root("fallback"),
    make_snapshot(
        Root, <<"Org--Name">>, <<"zzz">>, [{<<"z.txt">>, <<"Z">>}], false
    ),
    make_snapshot(
        Root, <<"Org--Name">>, <<"aaa">>, [{<<"a.txt">>, <<"A">>}], false
    ),
    with_cache_root(Root, fun() ->
        {ok, Path} = qwen_hub:snapshot(<<"Org/Name">>),
        ?assertEqual(<<"aaa">>, filename:basename(Path))
    end),
    cleanup(Root).

snapshot_missing_ref_falls_back_test() ->
    Root = root("missingref"),
    make_snapshot(Root, <<"Org--Name">>, <<"gone">>, [], true),
    file:del_dir_r(
        filename:join([
            Root, <<"models--Org--Name">>, <<"snapshots">>, <<"gone">>
        ])
    ),
    make_snapshot(
        Root, <<"Org--Name">>, <<"present">>, [{<<"p.txt">>, <<"P">>}], false
    ),
    with_cache_root(Root, fun() ->
        {ok, Path} = qwen_hub:snapshot(<<"Org/Name">>),
        ?assertEqual(<<"present">>, filename:basename(Path))
    end),
    cleanup(Root).

snapshot_nothing_cached_test() ->
    Root = root("empty"),
    file:make_dir(Root),
    with_cache_root(Root, fun() ->
        ?assertEqual({error, not_cached}, qwen_hub:snapshot(<<"Org/Name">>))
    end),
    cleanup(Root).

locate_requires_all_test() ->
    Root = root("locate"),
    make_snapshot(
        Root, <<"Org--Name">>, <<"c0">>, [{<<"a.txt">>, <<"A">>}], true
    ),
    with_cache_root(Root, fun() ->
        ?assertMatch({ok, _}, qwen_hub:locate(<<"Org/Name">>, [<<"a.txt">>])),
        ?assertEqual(
            {error, not_found},
            qwen_hub:locate(<<"Org/Name">>, [<<"a.txt">>, <<"b.txt">>])
        )
    end),
    cleanup(Root).

ensure_cached_test() ->
    Root = root("ensure"),
    make_snapshot(
        Root, <<"Org--Name">>, <<"c0">>, [{<<"a.txt">>, <<"A">>}], true
    ),
    with_cache_root(Root, fun() ->
        {ok, Path} = qwen_hub:ensure(<<"Org/Name">>, [<<"a.txt">>]),
        ?assertEqual(<<"c0">>, filename:basename(Path))
    end),
    cleanup(Root).
