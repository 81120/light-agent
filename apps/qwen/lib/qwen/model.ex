defmodule Qwen.Model do
  @moduledoc """
  Qwen3 embedding and reranking model.

  Wraps a `Qwen.Transformer` and its `Qwen.Tokenizer`. `load/2`
  resolves the model snapshot from the Hugging Face cache
  (downloading it if missing) and loads weights on the MLX backend.

  `embed/3` returns an L2-normalized last-token-pooled embedding
  vector; `rerank/3` returns the probability that a document is
  relevant to a query.
  """

  alias Qwen.{Hub, Tokenizer, Transformer}

  import Nx.Defn

  @default_instruct "Given a web search query, retrieve relevant passages that answer the query"

  @reranker_prefix "<|im_start|>system\nJudge whether the Document meets the requirements based on the Query and the Instruct provided. Note that the answer can only be \"yes\" or \"no\".<|im_end|>\n<|im_start|>user\n"
  @reranker_suffix "<|im_end|>\n<|im_start|>assistant\n<|im_start|>think\n\n<|im_start|>assistant\n\n"

  @embedding_repo "Qwen/Qwen3-Embedding-0.6B"
  @reranker_repo "Qwen/Qwen3-Reranker-0.6B"

  @files ["config.json", "tokenizer.json", "model.safetensors"]

  defstruct [:xf, :tok, :eos]

  @doc """
  Loads `repo_id` (default `#{@embedding_repo}`) from its HF snapshot,
  downloading missing files first. `dir:` loads from an explicit
  snapshot directory instead; `backend:` places the weights (default
  `Emily.Backend`).
  """
  @spec load(String.t(), keyword()) :: %__MODULE__{}
  def load(repo_id \\ @embedding_repo, opts \\ []) do
    dir = Keyword.get(opts, :dir) || Hub.ensure!(repo_id, @files)

    %__MODULE__{
      xf: Transformer.load(dir, Keyword.take(opts, [:backend])),
      tok: Tokenizer.load(Path.join(dir, "tokenizer.json")),
      eos: parse_eos(Path.join(dir, "config.json"))
    }
  end

  defp parse_eos(path) do
    json = path |> File.read!() |> Jason.decode!()

    case Map.get(json, "eos_token_id") do
      i when is_integer(i) -> [i]
      l when is_list(l) -> Enum.filter(l, &is_integer/1)
      _ -> [151_643]
    end
  end

  @doc """
  Loads the embedding model (`#{@embedding_repo}`).
  """
  @spec load_embedding(keyword()) :: %__MODULE__{}
  def load_embedding(opts \\ []), do: load(@embedding_repo, opts)

  @doc """
  Loads the reranker model (`#{@reranker_repo}`).
  """
  @spec load_reranker(keyword()) :: %__MODULE__{}
  def load_reranker(opts \\ []), do: load(@reranker_repo, opts)

  @doc """
  Embeds a single text; `instruct:` prefixes the query with an
  instruction as recommended for retrieval queries.
  """
  @spec embed(%__MODULE__{}, String.t(), keyword()) :: [float()]
  def embed(model, text, opts \\ []) do
    [v] = embed_batch(model, [text], opts)
    v
  end

  @doc """
  Embeds a batch of texts, padding to a common length.
  """
  @spec embed_batch(%__MODULE__{}, [String.t()], keyword()) :: [[float()]]
  def embed_batch(model, texts, opts \\ [])

  def embed_batch(_model, [], _opts), do: []

  def embed_batch(model, texts, opts) do
    instruct = Keyword.get(opts, :instruct)

    idss =
      Enum.map(texts, fn text ->
        text =
          if instruct, do: "Instruct: #{instruct}\nQuery:#{text}", else: text

        Tokenizer.encode(model.tok, text)
      end)

    {ids, lens} = pad_batch(idss)
    pooled = pool_last(Transformer.hidden_states(model.xf, ids), lens)
    d = Nx.axis_size(pooled, 1)
    f = pooled |> Nx.as_type(:f32) |> Nx.to_flat_list()

    for row <- 0..(Nx.axis_size(pooled, 0) - 1) do
      f |> Enum.slice(row * d, d) |> l2_normalize()
    end
  end

  @doc """
  Reranks a single document against a query, returning P(relevant).
  """
  @spec rerank(%__MODULE__{}, String.t(), String.t(), keyword()) :: float()
  def rerank(model, query, document, opts \\ []) do
    [s] = rerank_batch(model, query, [document], opts)
    s
  end

  @doc """
  Reranks a batch of documents against a query, returning
  P(relevant) for each.
  """
  @spec rerank_batch(%__MODULE__{}, String.t(), [String.t()], keyword()) :: [
          float()
        ]
  def rerank_batch(model, query, documents, opts \\ [])

  def rerank_batch(_model, _query, [], _opts), do: []

  def rerank_batch(model, query, documents, opts) do
    instruct = Keyword.get(opts, :instruct, @default_instruct)

    idss =
      Enum.map(documents, fn document ->
        user =
          "<Instruct>: #{instruct}\n<Query>: #{query}\n<Document>: #{document}"

        Tokenizer.encode(
          model.tok,
          @reranker_prefix <> user <> @reranker_suffix,
          add_eos: false
        )
      end)

    {ids, lens} = pad_batch(idss)
    logits = last_logits_batch(model, ids, lens)

    yes = token_id!(model.tok, "yes")
    no = token_id!(model.tok, "no")

    Enum.map(logits, fn v ->
      1.0 / (1.0 + :math.exp(Enum.at(v, no) - Enum.at(v, yes)))
    end)
  end

  defp last_logits_batch(model, ids, lens) do
    hidden = Transformer.hidden_states(model.xf, ids)
    pooled = pool_last(hidden, lens)
    logits = Nx.dot(pooled, Nx.transpose(Transformer.head(model.xf)))
    v = Nx.axis_size(logits, 1)
    f = logits |> Nx.as_type(:f32) |> Nx.to_flat_list()

    for row <- 0..(Nx.axis_size(logits, 0) - 1) do
      Enum.slice(f, row * v, v)
    end
  end

  defnp pool_last(h, lens) do
    {b, n, d} = Nx.shape(h)
    idx = Nx.add(Nx.multiply(Nx.iota({b}, type: {:s, 32}), n), lens) - 1
    Nx.take(Nx.reshape(h, {b * n, d}), idx, axis: 0)
  end

  defp pad_batch(idss) do
    n = idss |> Enum.map(&length/1) |> Enum.max()
    lens = idss |> Enum.map(&length/1) |> Nx.tensor(type: {:s, 32})

    ids =
      Nx.tensor(
        Enum.map(idss, fn ids -> pad_row(ids, n) end),
        type: {:s, 32}
      )

    {ids, lens}
  end

  defp pad_row(ids, n) do
    ids ++ List.duplicate(0, n - length(ids))
  end

  defp l2_normalize(v) do
    n2 = Enum.reduce(v, 0.0, &(&1 * &1 + &2))
    n = :math.sqrt(n2)

    if n == 0.0 do
      v
    else
      Enum.map(v, &(&1 / n))
    end
  end

  defp token_id!(tok, token) do
    case Tokenizer.token_id(tok, token) do
      {:ok, id} ->
        id

      :error ->
        raise ArgumentError, "Model.token_id: #{inspect(token)} not in vocab"
    end
  end
end
