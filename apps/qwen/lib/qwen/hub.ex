defmodule Qwen.Hub do
  @moduledoc """
  Hugging Face Hub cache management.

  Follows the standard `huggingface_hub` cache layout:

      <cache_root>/models--ORG--NAME/
        refs/main                commit hash pinned to "main"
        blobs/<etag-hash>        content-addressed file bodies
        snapshots/<commit>/<f>   symlinks into ../../blobs

  `cache_root/0` honors `HF_HUB_CACHE`, `HF_HOME`, `XDG_CACHE_HOME`,
  and `~/.cache/huggingface/hub` in that order, so a cache warmed by
  any other HF stack is reused as-is. Downloads go through
  `HF_ENDPOINT` (default `https://huggingface.co`).
  """

  @default_endpoint "https://huggingface.co"

  @spec cache_root() :: String.t()
  def cache_root do
    cond do
      root = System.get_env("HF_HUB_CACHE") ->
        root

      home = System.get_env("HF_HOME") ->
        Path.join(home, "hub")

      xdg = System.get_env("XDG_CACHE_HOME") ->
        Path.join(xdg, "huggingface/hub")

      true ->
        Path.join(System.user_home!(), ".cache/huggingface/hub")
    end
  end

  @spec endpoint() :: String.t()
  def endpoint, do: System.get_env("HF_ENDPOINT") || @default_endpoint

  @spec cache_dirname(String.t()) :: String.t()
  def cache_dirname(repo_id),
    do: "models--" <> String.replace(repo_id, "/", "--")

  @spec model_dir(String.t()) :: String.t()
  def model_dir(repo_id), do: Path.join(cache_root(), cache_dirname(repo_id))

  @doc """
  Returns the path of the locally cached snapshot for `repo_id`, if
  any. Prefers the commit pinned in `refs/main`; falls back to the
  first (sorted) snapshot directory.
  """
  @spec snapshot(String.t()) :: {:ok, String.t()} | {:error, :not_cached}
  def snapshot(repo_id) do
    snaps = Path.join(model_dir(repo_id), "snapshots")

    if File.dir?(snaps) do
      case snapshot_commit(repo_id, snaps) do
        commit when is_binary(commit) -> {:ok, Path.join(snaps, commit)}
        nil -> {:error, :not_cached}
      end
    else
      {:error, :not_cached}
    end
  end

  defp snapshot_commit(repo_id, snaps) do
    case ref_commit(repo_id) do
      commit when is_binary(commit) ->
        if File.dir?(Path.join(snaps, commit)) do
          commit
        else
          first_snapshot(snaps)
        end

      nil ->
        first_snapshot(snaps)
    end
  end

  defp ref_commit(repo_id) do
    refs = Path.join(model_dir(repo_id), "refs/main")

    with true <- File.regular?(refs),
         {:ok, content} <- File.read(refs) do
      String.trim(content)
    else
      _ -> nil
    end
  end

  defp first_snapshot(snaps) do
    with {:ok, entries} <- File.ls(snaps) do
      entries
      |> Enum.reject(&String.starts_with?(&1, "."))
      |> Enum.sort()
      |> Enum.find(&File.dir?(Path.join(snaps, &1)))
    else
      _ -> nil
    end
  end

  @doc """
  Returns a cached snapshot directory of `repo_id` in which every
  file in `files` is present.
  """
  @spec locate(String.t(), [String.t()]) ::
          {:ok, String.t()} | {:error, :not_found}
  def locate(repo_id, files) do
    with {:ok, dir} <- snapshot(repo_id),
         true <- Enum.all?(files, &File.exists?(Path.join(dir, &1))) do
      {:ok, dir}
    else
      _ -> {:error, :not_found}
    end
  end

  @doc """
  Returns a local snapshot directory containing `files`, downloading
  the missing pieces of the snapshot from the Hub when needed.
  """
  @spec ensure(String.t(), [String.t()]) ::
          {:ok, String.t()} | {:error, term()}
  def ensure(repo_id, files) do
    case locate(repo_id, files) do
      {:ok, dir} ->
        {:ok, dir}

      {:error, :not_found} ->
        download_snapshot(repo_id, files)
    end
  end

  @spec ensure!(String.t(), [String.t()]) :: String.t()
  def ensure!(repo_id, files) do
    case ensure(repo_id, files) do
      {:ok, dir} ->
        dir

      {:error, reason} ->
        raise ArgumentError,
              "Hub.ensure: failed to download #{repo_id} (#{inspect(reason)})"
    end
  end

  defp download_snapshot(repo_id, files) do
    with {:ok, commit} <- fetch_commit(repo_id) do
      files
      |> Enum.reduce_while(:ok, fn file, :ok ->
        case download_file(repo_id, commit, file) do
          :ok -> {:cont, :ok}
          {:error, reason} -> {:halt, {:error, {file, reason}}}
        end
      end)
      |> case do
        :ok -> {:ok, Path.join([model_dir(repo_id), "snapshots", commit])}
        {:error, _reason} = error -> error
      end
    end
  end

  defp fetch_commit(repo_id) do
    case Req.get("#{endpoint()}/api/models/#{repo_id}") do
      {:ok, %Req.Response{status: 200, body: %{"sha" => commit}}}
      when is_binary(commit) ->
        {:ok, commit}

      _ ->
        {:error, :api}
    end
  end

  defp download_file(repo_id, commit, filename) do
    dir = model_dir(repo_id)
    snap_file = Path.join([dir, "snapshots", commit, filename])

    if File.exists?(snap_file) do
      :ok
    else
      url = "#{endpoint()}/#{repo_id}/resolve/#{commit}/#{filename}"

      with :ok <- File.mkdir_p(Path.dirname(snap_file)),
           {:ok, sha} <- stream_to_blob(url, dir),
           :ok <- link_blob(sha, filename, snap_file) do
        :ok
      else
        {:error, reason} -> {:error, reason}
      end
    end
  end

  defp stream_to_blob(url, dir) do
    blob_dir = Path.join(dir, "blobs")
    tmp = Path.join(System.tmp_dir!(), "qwen-blob-#{System.unique_integer()}")

    with :ok <- File.mkdir_p(blob_dir),
         {:ok, %Req.Response{status: 200}} <-
           Req.get(url,
             into: File.stream!(tmp),
             retry: false,
             decode_body: false,
             compressed: false
           ),
         {:ok, sha} <- hash_file(tmp) do
      blob = Path.join(blob_dir, sha)

      case File.exists?(blob) do
        true ->
          File.rm(tmp)
          {:ok, sha}

        false ->
          with :ok <- File.rename(tmp, blob), do: {:ok, sha}
      end
    else
      {:error, reason} ->
        File.rm(tmp)
        {:error, reason}

      {:ok, %Req.Response{status: status}} ->
        File.rm(tmp)
        {:error, {:http, status}}
    end
  end

  defp hash_file(path) do
    case File.open(path, [:read, :binary]) do
      {:ok, device} ->
        result = do_hash(device, :crypto.hash_init(:sha256))
        File.close(device)
        result

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp do_hash(device, hash) do
    case IO.binread(device, 1_048_576) do
      :eof -> {:ok, :crypto.hash_final(hash)}
      {:ok, chunk} -> do_hash(device, :crypto.hash_update(hash, chunk))
      {:error, reason} -> {:error, reason}
    end
  end

  defp link_blob(sha, filename, snap_file) do
    depth = filename |> String.split("/") |> length()
    ups = String.duplicate("../", depth + 1)
    File.rm(snap_file)
    File.ln_s(Path.join(ups, "blobs/#{sha}"), snap_file)
  end
end
