defmodule Qwen do
  @moduledoc """
  Local Qwen3 embedding and reranking models.

  Runs Qwen3-Embedding-0.6B and Qwen3-Reranker-0.6B fully locally on
  Apple Silicon via Emily (Elixir bindings for MLX). Weights are
  fetched on demand from the Hugging Face Hub into the standard
  `~/.cache/huggingface/hub` layout (`models--ORG--NAME` with
  `refs`, `blobs`, `snapshots`), so a cache warmed by any other HF
  stack is reused as-is.
  """
end
