defmodule Qwen.ModelTest do
  use ExUnit.Case, async: true

  alias Qwen.{Model, Tokenizer, Transformer}

  @hidden 16
  @vocab 99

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

  defp ones(shape), do: Nx.broadcast(Nx.tensor(1.0, type: {:f, 32}), shape)

  defp tok do
    vocab =
      Enum.map(33..126, fn c -> {<<c>>, c - 33} end) ++
        [{"Ġ", 94}, {"yes", 95}, {"no", 96}, {"Ċ", 97}]

    Tokenizer.make(vocab, [], [], 98)
  end

  defp xf do
    cfg = %Transformer.Cfg{
      n_layers: 2,
      hidden: @hidden,
      n_heads: 4,
      n_kv_heads: 2,
      head_dim: 4,
      intermediate: 32,
      eps: 1.0e-6,
      rope_theta: 10_000.0,
      vocab: @vocab,
      tied: true,
      scale: 0.5
    }

    embed = weight({@vocab, @hidden}, 1)

    layers =
      for i <- 0..1 do
        %Transformer.Layer{
          ln1: ones({@hidden}),
          ln2: ones({@hidden}),
          q_proj: weight({16, @hidden}, 10 + i),
          k_proj: weight({8, @hidden}, 20 + i),
          v_proj: weight({8, @hidden}, 30 + i),
          o_proj: weight({16, @hidden}, 40 + i),
          q_norm: ones({4}),
          k_norm: ones({4}),
          gate_proj: weight({32, @hidden}, 50 + i),
          up_proj: weight({32, @hidden}, 60 + i),
          down_proj: weight({@hidden, 32}, 70 + i)
        }
      end

    %Transformer{
      cfg: cfg,
      embed: embed,
      layers: layers,
      norm: ones({@hidden}),
      lm_head: embed
    }
  end

  defp model, do: %Model{xf: xf(), tok: tok(), eos: [98]}

  defp norm(v), do: :math.sqrt(Enum.reduce(v, 0.0, &(&1 * &1 + &2)))

  defp close(a, b, eps),
    do: Enum.zip(a, b) |> Enum.all?(fn {x, y} -> abs(x - y) <= eps end)

  test "embed returns a unit-norm hidden-size vector" do
    v = Model.embed(model(), "hello world")

    assert length(v) == @hidden
    assert_in_delta norm(v), 1.0, 1.0e-5
  end

  test "embed_batch handles empty batches and padding invariance" do
    m = model()
    assert Model.embed_batch(m, []) == []

    [solo] = Model.embed_batch(m, ["hello"])
    [short, long] = Model.embed_batch(m, ["hello", "a much longer text here"])

    assert close(solo, short, 1.0e-6)
    assert not close(short, long, 1.0e-6)
    assert_in_delta norm(long), 1.0, 1.0e-5
  end

  test "embed is deterministic and instruct changes the query" do
    m = model()

    assert close(Model.embed(m, "hello"), Model.embed(m, "hello"), 0.0)

    assert not close(
             Model.embed(m, "hello"),
             Model.embed(m, "hello", instruct: "find it"),
             1.0e-9
           )
  end

  test "rerank returns probabilities and batch matches single" do
    m = model()

    assert Model.rerank_batch(m, "query", []) == []

    scores = Model.rerank_batch(m, "query", ["doc one", "doc two"])

    assert length(scores) == 2
    assert Enum.all?(scores, &(&1 > 0.0 and &1 < 1.0))

    s1 = Model.rerank(m, "query", "doc one")
    assert s1 == hd(scores)
  end
end
