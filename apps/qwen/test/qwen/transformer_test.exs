defmodule Qwen.TransformerTest do
  use ExUnit.Case, async: true

  alias Qwen.{Safetensors, Transformer}

  @n_layers 2
  @hidden 16
  @n_heads 4
  @n_kv_heads 2
  @head_dim 4
  @intermediate 32
  @vocab 100

  defp weight(shape, seed) do
    :rand.seed(:exsss, {seed, seed, seed})

    shape
    |> Tuple.product()
    |> then(fn n ->
      for _ <- 1..n do
        :rand.uniform() * 0.02 - 0.01
      end
    end)
    |> Nx.tensor(type: {:f, 32})
    |> Nx.reshape(shape)
  end

  defp build_dir! do
    dir = Path.join(System.tmp_dir!(), "qwen-tiny-#{System.unique_integer()}")
    File.mkdir_p!(dir)

    config = %{
      "num_hidden_layers" => @n_layers,
      "hidden_size" => @hidden,
      "num_attention_heads" => @n_heads,
      "num_key_value_heads" => @n_kv_heads,
      "head_dim" => @head_dim,
      "intermediate_size" => @intermediate,
      "rms_norm_eps" => 1.0e-6,
      "rope_theta" => 10_000.0,
      "vocab_size" => @vocab,
      "tie_word_embeddings" => true
    }

    File.write!(Path.join(dir, "config.json"), Jason.encode!(config))

    tensors = %{
      "model.embed_tokens.weight" => weight({@vocab, @hidden}, 1),
      "model.norm.weight" =>
        Nx.broadcast(Nx.tensor(1.0, type: {:f, 32}), {@hidden})
    }

    tensors =
      Enum.reduce(0..(@n_layers - 1), tensors, fn i, acc ->
        base = "model.layers.#{i}"

        Map.merge(acc, %{
          "#{base}.input_layernorm.weight" =>
            Nx.broadcast(Nx.tensor(1.0, type: {:f, 32}), {@hidden}),
          "#{base}.post_attention_layernorm.weight" =>
            Nx.broadcast(Nx.tensor(1.0, type: {:f, 32}), {@hidden}),
          "#{base}.self_attn.q_proj.weight" =>
            weight({@n_heads * @head_dim, @hidden}, 10 + i),
          "#{base}.self_attn.k_proj.weight" =>
            weight({@n_kv_heads * @head_dim, @hidden}, 20 + i),
          "#{base}.self_attn.v_proj.weight" =>
            weight({@n_kv_heads * @head_dim, @hidden}, 30 + i),
          "#{base}.self_attn.o_proj.weight" =>
            weight({@n_heads * @head_dim, @hidden}, 40 + i),
          "#{base}.self_attn.q_norm.weight" =>
            Nx.broadcast(Nx.tensor(1.0, type: {:f, 32}), {@head_dim}),
          "#{base}.self_attn.k_norm.weight" =>
            Nx.broadcast(Nx.tensor(1.0, type: {:f, 32}), {@head_dim}),
          "#{base}.mlp.gate_proj.weight" =>
            weight({@intermediate, @hidden}, 50 + i),
          "#{base}.mlp.up_proj.weight" =>
            weight({@intermediate, @hidden}, 60 + i),
          "#{base}.mlp.down_proj.weight" =>
            weight({@hidden, @intermediate}, 70 + i)
        })
      end)

    # Build the safetensors file with proper offsets.
    {header, _offset} =
      Enum.reduce(tensors, {%{}, 0}, fn {name, t}, {hdr, offset} ->
        bin = Nx.to_binary(t)

        meta = %{
          "dtype" => "F32",
          "shape" => Tuple.to_list(Nx.shape(t)),
          "data_offsets" => [offset, offset + byte_size(bin)]
        }

        {Map.put(hdr, name, meta), offset + byte_size(bin)}
      end)

    header_bin = Jason.encode!(header)
    body = Enum.map_join(tensors, fn {_name, t} -> Nx.to_binary(t) end)

    File.write!(
      Path.join(dir, "model.safetensors"),
      <<byte_size(header_bin)::little-size(64), header_bin::binary,
        body::binary>>
    )

    on_exit(fn -> File.rm_rf!(dir) end)
    dir
  end

  test "load parses cfg and strips model. prefix" do
    t = Transformer.load(build_dir!(), backend: Nx.BinaryBackend)

    assert t.cfg.n_layers == @n_layers
    assert t.cfg.hidden == @hidden
    assert t.cfg.tied
    assert Nx.shape(t.embed) == {@vocab, @hidden}
    assert Nx.shape(t.lm_head) == {@vocab, @hidden}
    assert length(t.layers) == @n_layers
    assert Nx.shape(hd(t.layers).q_proj) == {@n_heads * @head_dim, @hidden}
    assert Nx.shape(hd(t.layers).k_proj) == {@n_kv_heads * @head_dim, @hidden}
  end

  test "hidden_states returns {b, n, hidden} finite values" do
    t = Transformer.load(build_dir!(), backend: Nx.BinaryBackend)
    ids = Nx.tensor([[1, 2, 3], [4, 5, 6]], type: {:s, 32})

    h = Transformer.hidden_states(t, ids)

    assert Nx.shape(h) == {2, 3, @hidden}
    values = Nx.to_flat_list(h)
    assert Enum.all?(values, &is_number/1)
    assert Enum.all?(values, &(!(&1 > 1.0e6 || &1 < -1.0e6)))

    h1 = Transformer.hidden_states(t, Nx.tensor([[7, 8]], type: {:s, 32}))
    assert Nx.shape(h1) == {1, 2, @hidden}
  end

  test "missing weight raises" do
    dir = build_dir!()
    File.rm_rf!(Path.join(dir, "model.safetensors"))

    assert_raise ArgumentError, ~r/no \.safetensors/, fn ->
      Transformer.load(dir, backend: Nx.BinaryBackend)
    end
  end
end
