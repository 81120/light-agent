defmodule Qwen.ModelIntegrationTest do
  use ExUnit.Case, async: false

  alias Qwen.{Hub, Model}

  @embedding_repo "Qwen/Qwen3-Embedding-0.6B"
  @reranker_repo "Qwen/Qwen3-Reranker-0.6B"
  @files ["config.json", "tokenizer.json", "model.safetensors"]

  defp norm(v), do: :math.sqrt(Enum.reduce(v, 0.0, &(&1 * &1 + &2)))

  defp cos(a, b) do
    dot = Enum.zip(a, b) |> Enum.reduce(0.0, fn {x, y}, acc -> acc + x * y end)
    dot / (norm(a) * norm(b))
  end

  test "embedding model embeds real texts" do
    case Hub.locate(@embedding_repo, @files) do
      {:ok, dir} ->
        model = Model.load(@embedding_repo, dir: dir)
        q = "What is the capital of France?"

        v = Model.embed(model, q)
        assert length(v) == 1024
        assert_in_delta norm(v), 1.0, 1.0e-3

        assert cos(v, Model.embed(model, q)) > 0.999999
        assert cos(v, Model.embed(model, "How to bake a chocolate cake")) < 0.5

      {:error, :not_found} ->
        :ok
    end
  end

  test "reranker model scores relevance" do
    case Hub.locate(@reranker_repo, @files) do
      {:ok, dir} ->
        model = Model.load(@reranker_repo, dir: dir)
        q = "What is the capital of France?"
        rel_doc = "The capital of France is Paris."
        irr_doc = "My favorite color is blue."

        rel = Model.rerank(model, q, rel_doc)
        irr = Model.rerank(model, q, irr_doc)

        assert rel > 0.5 and rel < 1.0
        assert irr > 0.0 and irr < 0.5
        assert rel > irr

        [r1, r2] = Model.rerank_batch(model, q, [rel_doc, irr_doc])
        assert_in_delta r1, rel, 1.0e-4
        assert_in_delta r2, irr, 1.0e-4

      {:error, :not_found} ->
        :ok
    end
  end
end
