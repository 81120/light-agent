-module(qwen_model).

-export([
    load/1, load/2,
    embed/2, embed/3,
    embed_batch/2,
    rerank/3,
    rerank_batch/3
]).

-export_type([model/0]).

-type model() :: map().

-spec load(binary()) -> model().
-spec load(binary(), [{atom(), term()}]) -> model().
-spec embed(model(), binary()) -> [float()].
-spec embed(model(), binary(), [{atom(), term()}]) -> [float()].
-spec embed_batch(model(), [binary()]) -> [[float()]].
-spec rerank(model(), binary(), binary()) -> float().
-spec rerank_batch(model(), binary(), [binary()]) -> [float()].

load(Repo) ->
    load(Repo, []).

load(Repo, Opts) ->
    Dir =
        case opt(dir, Opts, nil) of
            nil ->
                case
                    qwen_hub:locate(Repo, [
                        <<"config.json">>,
                        <<"tokenizer.json">>,
                        <<"model.safetensors">>
                    ])
                of
                    {ok, D} -> D;
                    {error, Reason} -> erlang:error({not_cached, Repo, Reason})
                end;
            D ->
                D
        end,
    Kind =
        case binary:match(Repo, <<"Reranker">>) of
            nomatch -> embedding;
            _ -> rerank
        end,
    #{repo => Repo, dir => Dir, kind => Kind}.

embed(Model, Text) ->
    embed(Model, Text, []).

embed(Model, Text, Opts) ->
    Instruct =
        case opt(instruct, Opts, nil) of
            nil -> null;
            Value -> Value
        end,
    request(#{
        <<"op">> => <<"embed">>,
        <<"model">> => maps:get(dir, Model),
        <<"text">> => Text,
        <<"instruct">> => Instruct
    }).

embed_batch(Model, Texts) ->
    request(#{
        <<"op">> => <<"embed_batch">>,
        <<"model">> => maps:get(dir, Model),
        <<"texts">> => Texts
    }).

rerank(Model, Query, Document) ->
    request(#{
        <<"op">> => <<"rerank">>,
        <<"model">> => maps:get(dir, Model),
        <<"query">> => Query,
        <<"document">> => Document
    }).

rerank_batch(Model, Query, Documents) ->
    request(#{
        <<"op">> => <<"rerank_batch">>,
        <<"model">> => maps:get(dir, Model),
        <<"query">> => Query,
        <<"documents">> => Documents
    }).

request(Payload) ->
    case qwen_port:call(Payload) of
        {ok, #{<<"ok">> := true, <<"data">> := Data}} ->
            Data;
        {ok, Other} ->
            erlang:error({qwen_error, Other});
        {error, Reason} ->
            erlang:error({qwen_port, Reason})
    end.

opt(Key, Opts, Default) ->
    case lists:keyfind(Key, 1, Opts) of
        {Key, Value} -> Value;
        false -> Default
    end.
