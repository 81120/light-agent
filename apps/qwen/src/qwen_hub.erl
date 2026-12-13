-module(qwen_hub).

-export([
    cache_root/0,
    endpoint/0,
    cache_dirname/1,
    model_dir/1,
    snapshot/1,
    locate/2,
    ensure/2,
    ensure_bang/2
]).

-spec cache_root() -> binary().
-spec endpoint() -> binary().
-spec cache_dirname(binary()) -> binary().
-spec model_dir(binary()) -> binary().
-spec snapshot(binary()) -> {ok, binary()} | {error, not_cached}.
-spec locate(binary(), [binary()]) -> {ok, binary()} | {error, not_found}.
-spec ensure(binary(), [binary()]) -> {ok, binary()} | {error, term()}.
-spec ensure_bang(binary(), [binary()]) -> binary().

-define(DEFAULT_ENDPOINT, <<"https://huggingface.co">>).

cache_root() ->
    case env(<<"HF_HUB_CACHE">>) of
        nil ->
            case env(<<"HF_HOME">>) of
                nil ->
                    case env(<<"XDG_CACHE_HOME">>) of
                        nil ->
                            join(user_home(), <<".cache/huggingface/hub">>);
                        Xdg ->
                            join(Xdg, <<"huggingface/hub">>)
                    end;
                Home ->
                    join(Home, <<"hub">>)
            end;
        Root ->
            Root
    end.

endpoint() ->
    case env(<<"HF_ENDPOINT">>) of
        nil -> ?DEFAULT_ENDPOINT;
        Value -> Value
    end.

cache_dirname(RepoId) ->
    <<"models--",
        (binary:replace(RepoId, <<"/">>, <<"--">>, [global]))/binary>>.

model_dir(RepoId) ->
    join(cache_root(), cache_dirname(RepoId)).

snapshot(RepoId) ->
    Snaps = join(model_dir(RepoId), <<"snapshots">>),
    case filelib:is_dir(Snaps) of
        false ->
            {error, not_cached};
        true ->
            case snapshot_commit(RepoId, Snaps) of
                nil -> {error, not_cached};
                Commit -> {ok, join(Snaps, Commit)}
            end
    end.

snapshot_commit(RepoId, Snaps) ->
    case ref_commit(RepoId) of
        nil ->
            first_snapshot(Snaps);
        Commit ->
            case filelib:is_dir(join(Snaps, Commit)) of
                true -> Commit;
                false -> first_snapshot(Snaps)
            end
    end.

ref_commit(RepoId) ->
    Refs = join(model_dir(RepoId), <<"refs/main">>),
    case filelib:is_regular(Refs) of
        true ->
            case file:read_file(Refs) of
                {ok, Content} -> string:trim(Content);
                _ -> nil
            end;
        false ->
            nil
    end.

first_snapshot(Snaps) ->
    case file:list_dir(Snaps) of
        {ok, Entries0} ->
            Entries = [unicode:characters_to_binary(E) || E <- Entries0],
            Candidates = lists:sort([
                E
             || E <- Entries, not starts_with(E, <<".">>)
            ]),
            first_dir(Candidates, Snaps);
        _ ->
            nil
    end.

first_dir([], _Snaps) ->
    nil;
first_dir([E | Rest], Snaps) ->
    case filelib:is_dir(join(Snaps, E)) of
        true -> E;
        false -> first_dir(Rest, Snaps)
    end.

locate(RepoId, Files) ->
    case snapshot(RepoId) of
        {ok, Dir} ->
            case
                lists:all(fun(F) -> filelib:is_file(join(Dir, F)) end, Files)
            of
                true -> {ok, Dir};
                false -> {error, not_found}
            end;
        _ ->
            {error, not_found}
    end.

ensure(RepoId, Files) ->
    case locate(RepoId, Files) of
        {ok, Dir} -> {ok, Dir};
        {error, not_found} -> download_snapshot(RepoId, Files)
    end.

ensure_bang(RepoId, Files) ->
    case ensure(RepoId, Files) of
        {ok, Dir} -> Dir;
        {error, Reason} -> erlang:error({hub_ensure_failed, RepoId, Reason})
    end.

download_snapshot(RepoId, Files) ->
    case fetch_commit(RepoId) of
        {ok, Commit} ->
            case download_all(RepoId, Commit, Files) of
                ok -> {ok, join3(model_dir(RepoId), <<"snapshots">>, Commit)};
                {error, _} = Error -> Error
            end;
        {error, _} = Error ->
            Error
    end.

download_all(_RepoId, _Commit, []) ->
    ok;
download_all(RepoId, Commit, [File | Rest]) ->
    case download_file(RepoId, Commit, File) of
        ok -> download_all(RepoId, Commit, Rest);
        {error, Reason} -> {error, {File, Reason}}
    end.

fetch_commit(RepoId) ->
    Url = <<(endpoint())/binary, "/api/models/", RepoId/binary>>,
    case http_get(Url) of
        {ok, 200, Body} ->
            try json:decode(Body) of
                Json when is_map(Json) ->
                    case maps:get(<<"sha">>, Json, nil) of
                        Sha when is_binary(Sha) -> {ok, Sha};
                        _ -> {error, api}
                    end;
                _ ->
                    {error, api}
            catch
                _:_ -> {error, api}
            end;
        {ok, _Status, _Body} ->
            {error, api};
        {error, Reason} ->
            {error, Reason}
    end.

download_file(RepoId, Commit, FileName) ->
    Dir = model_dir(RepoId),
    SnapFile = join3(Dir, <<"snapshots">>, join(Commit, FileName)),
    case filelib:is_file(SnapFile) of
        true ->
            ok;
        false ->
            Url = <<
                (endpoint())/binary,
                "/",
                RepoId/binary,
                "/resolve/",
                Commit/binary,
                "/",
                FileName/binary
            >>,
            _ = filelib:ensure_dir(SnapFile),
            case stream_to_blob(Url, Dir) of
                {ok, Sha} -> link_blob(Sha, FileName, SnapFile);
                {error, _} = Error -> Error
            end
    end.

stream_to_blob(Url, Dir) ->
    BlobDir = join(Dir, <<"blobs">>),
    Tmp = join(
        tmp_dir(),
        <<"qwen-blob-",
            (integer_to_binary(erlang:unique_integer([positive])))/binary>>
    ),
    ok = filelib:ensure_dir(join(BlobDir, <<"x">>)),
    case http_get(Url) of
        {ok, 200, Body} ->
            ok = file:write_file(Tmp, Body),
            case hash_file(Tmp) of
                {ok, Sha} ->
                    Blob = join(BlobDir, Sha),
                    case filelib:is_file(Blob) of
                        true ->
                            _ = file:delete(Tmp),
                            {ok, Sha};
                        false ->
                            case file:rename(Tmp, Blob) of
                                ok ->
                                    {ok, Sha};
                                {error, _} = Error ->
                                    _ = file:delete(Tmp),
                                    Error
                            end
                    end;
                {error, _} = Error ->
                    _ = file:delete(Tmp),
                    Error
            end;
        {ok, Status, _Body} ->
            _ = file:delete(Tmp),
            {error, {http, Status}};
        {error, Reason} ->
            _ = file:delete(Tmp),
            {error, Reason}
    end.

http_get(Url) ->
    ensure_otp_paths(),
    {ok, _} = application:ensure_all_started(inets),
    {ok, _} = application:ensure_all_started(ssl),
    UrlStr = binary_to_list(Url),
    case
        httpc:request(get, {UrlStr, [], "text/plain", []}, [], [
            {body_format, binary}
        ])
    of
        {ok, {{_V, Status, _R}, _Headers, Body}} -> {ok, Status, Body};
        {error, Reason} -> {error, Reason}
    end.

hash_file(Path) ->
    case file:read_file(Path) of
        {ok, Bin} ->
            {ok, string:lowercase(binary:encode_hex(crypto:hash(sha256, Bin)))};
        {error, Reason} ->
            {error, Reason}
    end.

link_blob(Sha, FileName, SnapFile) ->
    Depth = length(binary:split(FileName, <<"/">>, [global])),
    Ups = binary:copy(<<"../">>, Depth + 1),
    _ = file:delete(SnapFile),
    file:make_symlink(<<Ups/binary, "blobs/", Sha/binary>>, SnapFile).

ensure_otp_paths() ->
    Root = code:root_dir(),
    Dirs = filelib:wildcard(filename:join([Root, "lib", "*", "ebin"])),
    lists:foreach(fun code:add_pathz/1, Dirs),
    ok.

env(Name) ->
    case os:getenv(binary_to_list(Name)) of
        false -> nil;
        "" -> nil;
        Value -> list_to_binary(Value)
    end.

user_home() ->
    case env(<<"HOME">>) of
        nil -> <<"/tmp">>;
        Home -> Home
    end.

tmp_dir() ->
    case env(<<"TMPDIR">>) of
        nil -> <<"/tmp">>;
        Dir -> Dir
    end.

join(A, B) -> filename:join(A, B).
join3(A, B, C) -> filename:join([A, B, C]).

starts_with(Bin, Prefix) ->
    byte_size(Bin) >= byte_size(Prefix) andalso
        binary_part(Bin, 0, byte_size(Prefix)) =:= Prefix.
