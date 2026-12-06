defmodule Qwen.Transformer do
  @moduledoc """
  Qwen3 dense transformer (embedding/reranking forward path).

  Port of the OCaml `pi` transformer without the generation-only
  parts: no KV cache, no sampling, no quantization. The forward pass
  runs as an `Nx.Defn` function over the weights (on `Emily.Backend`
  by default, i.e. on Apple GPU via MLX; pass `backend:` to `load/2`
  to place weights elsewhere). `Emily.Fast` kernels (RMSNorm, RoPE,
  SDPA) dispatch to fused MLX kernels when compiled on Emily and to
  equivalent pure-Nx fallbacks otherwise.

  `lm_head` is always a tensor: when `tie_word_embeddings` is set it
  aliases `embed` (and `head/1` returns it), otherwise it is the
  separate `lm_head.weight`.
  """

  import Nx.Defn

  defmodule Cfg do
    @moduledoc false

    @enforce_keys [
      :n_layers,
      :hidden,
      :n_heads,
      :n_kv_heads,
      :head_dim,
      :intermediate,
      :eps,
      :rope_theta,
      :vocab,
      :tied,
      :scale
    ]

    defstruct @enforce_keys
  end

  defmodule Layer do
    @moduledoc false
    @derive {Nx.Container,
             containers: [
               :ln1,
               :ln2,
               :q_proj,
               :k_proj,
               :v_proj,
               :o_proj,
               :q_norm,
               :k_norm,
               :gate_proj,
               :up_proj,
               :down_proj
             ]}

    @enforce_keys [
      :ln1,
      :ln2,
      :q_proj,
      :k_proj,
      :v_proj,
      :o_proj,
      :q_norm,
      :k_norm,
      :gate_proj,
      :up_proj,
      :down_proj
    ]

    defstruct @enforce_keys
  end

  @derive {Nx.Container,
           containers: [:embed, :layers, :norm, :lm_head], keep: [:cfg]}
  defstruct [:cfg, :embed, :layers, :norm, :lm_head]

  @doc """
  Runs the transformer over a batch of token ids (`s32` tensor of
  shape `{batch, seq}`) and returns the final hidden states
  `{batch, seq, hidden}`.
  """
  @spec hidden_states(%__MODULE__{}, Nx.Tensor.t()) :: Nx.Tensor.t()
  def hidden_states(%__MODULE__{} = t, ids) do
    layers =
      t.layers
      |> Enum.with_index()
      |> Map.new(fn {layer, i} -> {i, layer} end)

    do_hidden_states(%{t | layers: layers}, ids)
  end

  defnp do_hidden_states(t, ids) do
    x = Nx.take(t.embed, ids, axis: 0)
    x = reduce_layers(t, x)
    Emily.Fast.rms_norm(x, t.norm, eps: t.cfg.eps)
  end

  deftransformp reduce_layers(t, x) do
    Enum.reduce(0..(t.cfg.n_layers - 1), x, fn i, x ->
      block(t, t.layers[i], x)
    end)
  end

  @doc """
  The output projection weights: `lm_head` when present, `embed`
  when tied.
  """
  @spec head(%__MODULE__{}) :: Nx.Tensor.t()
  def head(t), do: t.lm_head

  @doc """
  Loads config and weights from a model snapshot directory.
  """
  @spec load(String.t(), keyword()) :: %__MODULE__{}
  def load(dir, opts \\ []) do
    cfg = parse_cfg(Path.join(dir, "config.json"))
    backend = Keyword.get(opts, :backend, Emily.Backend)
    tbl = load_weight_table(dir, backend)

    embed = weight!(tbl, "embed_tokens.weight")
    lm_head = Map.get(tbl, "lm_head.weight")

    %__MODULE__{
      cfg: cfg,
      embed: embed,
      layers: Enum.map(0..(cfg.n_layers - 1), &load_layer(tbl, &1)),
      norm: weight!(tbl, "norm.weight"),
      lm_head: lm_head || embed
    }
  end

  defp parse_cfg(path) do
    json = path |> File.read!() |> Jason.decode!()

    head_dim = json["head_dim"]

    %Cfg{
      n_layers: json["num_hidden_layers"],
      hidden: json["hidden_size"],
      n_heads: json["num_attention_heads"],
      n_kv_heads: json["num_key_value_heads"],
      head_dim: head_dim,
      intermediate: json["intermediate_size"],
      eps: num(json, "rms_norm_eps"),
      rope_theta: num(json, "rope_theta"),
      vocab: json["vocab_size"],
      tied: json["tie_word_embeddings"] == true,
      scale: 1.0 / :math.pow(head_dim, 0.5)
    }
  end

  defp num(json, key) do
    case Map.get(json, key) do
      f when is_float(f) -> f
      i when is_integer(i) -> i * 1.0
      _ -> 0.0
    end
  end

  defp load_weight_table(dir, backend) do
    shards =
      dir
      |> File.ls!()
      |> Enum.filter(&String.ends_with?(&1, ".safetensors"))
      |> Enum.sort()

    if shards == [] do
      raise ArgumentError, "Transformer.load: no .safetensors file in #{dir}"
    end

    shards
    |> Enum.flat_map(fn shard ->
      dir
      |> Path.join(shard)
      |> Qwen.Safetensors.load!(backend: backend)
      |> Enum.map(fn {k, v} -> {strip_model_prefix(k), v} end)
    end)
    |> Map.new()
  end

  defp strip_model_prefix("model." <> rest), do: rest
  defp strip_model_prefix(k), do: k

  defp weight!(tbl, name) do
    Map.get(tbl, name) ||
      raise ArgumentError, "Transformer.load: missing weight #{name}"
  end

  defp load_layer(tbl, i) do
    %Layer{
      ln1: weight!(tbl, "layers.#{i}.input_layernorm.weight"),
      ln2: weight!(tbl, "layers.#{i}.post_attention_layernorm.weight"),
      q_proj: weight!(tbl, "layers.#{i}.self_attn.q_proj.weight"),
      k_proj: weight!(tbl, "layers.#{i}.self_attn.k_proj.weight"),
      v_proj: weight!(tbl, "layers.#{i}.self_attn.v_proj.weight"),
      o_proj: weight!(tbl, "layers.#{i}.self_attn.o_proj.weight"),
      q_norm: weight!(tbl, "layers.#{i}.self_attn.q_norm.weight"),
      k_norm: weight!(tbl, "layers.#{i}.self_attn.k_norm.weight"),
      gate_proj: weight!(tbl, "layers.#{i}.mlp.gate_proj.weight"),
      up_proj: weight!(tbl, "layers.#{i}.mlp.up_proj.weight"),
      down_proj: weight!(tbl, "layers.#{i}.mlp.down_proj.weight")
    }
  end

  defnp block(t, layer, x) do
    r = attention(t, layer, Emily.Fast.rms_norm(x, layer.ln1, eps: t.cfg.eps))
    h = Nx.add(x, r)
    m = mlp(layer, Emily.Fast.rms_norm(h, layer.ln2, eps: t.cfg.eps))
    Nx.add(h, m)
  end

  defnp attention(t, layer, x) do
    cfg = t.cfg
    hd = cfg.head_dim
    {b, n, _hidden} = Nx.shape(x)

    q = Nx.dot(x, Nx.transpose(layer.q_proj))
    k = Nx.dot(x, Nx.transpose(layer.k_proj))
    v = Nx.dot(x, Nx.transpose(layer.v_proj))

    q =
      Emily.Fast.rms_norm(
        Nx.reshape(q, {b, n, cfg.n_heads, hd}),
        layer.q_norm,
        eps: cfg.eps
      )

    k =
      Emily.Fast.rms_norm(
        Nx.reshape(k, {b, n, cfg.n_kv_heads, hd}),
        layer.k_norm,
        eps: cfg.eps
      )

    q = Nx.transpose(q, axes: [0, 2, 1, 3])
    k = Nx.transpose(k, axes: [0, 2, 1, 3])

    v =
      v
      |> Nx.reshape({b, n, cfg.n_kv_heads, hd})
      |> Nx.transpose(axes: [0, 2, 1, 3])

    offset = Nx.tensor(0)

    q =
      Emily.Fast.rope(q, offset,
        dims: hd,
        traditional: false,
        base: cfg.rope_theta,
        scale: 1.0
      )

    k =
      Emily.Fast.rope(k, offset,
        dims: hd,
        traditional: false,
        base: cfg.rope_theta,
        scale: 1.0
      )

    o =
      Emily.Fast.scaled_dot_product_attention(q, k, v,
        scale: cfg.scale,
        causal: n > 1
      )

    o
    |> Nx.transpose(axes: [0, 2, 1, 3])
    |> Nx.reshape({b, n, cfg.n_heads * hd})
    |> Nx.dot(Nx.transpose(layer.o_proj))
  end

  defnp mlp(layer, x) do
    gate = Nx.dot(x, Nx.transpose(layer.gate_proj))
    up = Nx.dot(x, Nx.transpose(layer.up_proj))

    Nx.dot(
      Nx.multiply(Nx.sigmoid(gate), gate) |> Nx.multiply(up),
      Nx.transpose(layer.down_proj)
    )
  end
end
