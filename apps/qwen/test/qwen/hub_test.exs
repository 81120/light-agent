defmodule Qwen.HubTest do
  use ExUnit.Case, async: false

  @repo "models--Qwen--Qwen3-Embedding-0.6B"

  defp with_cache_root(root, fun) do
    old = System.get_env("HF_HUB_CACHE")
    System.put_env("HF_HUB_CACHE", root)

    try do
      fun.()
    after
      if old,
        do: System.put_env("HF_HUB_CACHE", old),
        else: System.delete_env("HF_HUB_CACHE")
    end
  end

  defp make_snapshot!(root, repo, commit, files, ref? \\ true) do
    dir = Path.join([root, "models--" <> repo])

    for {name, content} <- files do
      blob = Path.join(dir, "blobs")
      File.mkdir_p!(blob)
      blob_path = Path.join(blob, "sha256-#{name}")
      File.write!(blob_path, content)

      snap = Path.join([dir, "snapshots", commit])
      File.mkdir_p!(Path.dirname(Path.join(snap, name)))

      File.ln_s!(
        Path.join("../..", "blobs/sha256-#{name}"),
        Path.join(snap, name)
      )
    end

    if ref? do
      File.mkdir_p!(Path.join(dir, "refs"))
      File.write!(Path.join(dir, "refs/main"), commit)
    end

    dir
  end

  test "cache_dirname" do
    assert Qwen.Hub.cache_dirname("Qwen/Qwen3-Embedding-0.6B") == @repo
  end

  test "cache_root honors env" do
    with_cache_root("/tmp/hub-x", fn ->
      assert Qwen.Hub.cache_root() == "/tmp/hub-x"
    end)
  end

  test "snapshot prefers refs/main commit" do
    root = System.tmp_dir!() |> Path.join("hub-test-#{System.unique_integer()}")
    make_snapshot!(root, "Org--Name", "aaa", [{"a.txt", "A"}])
    make_snapshot!(root, "Org--Name", "bbb", [{"b.txt", "B"}], false)
    on_exit(fn -> File.rm_rf!(root) end)

    with_cache_root(root, fn ->
      assert {:ok, path} = Qwen.Hub.snapshot("Org/Name")
      assert Path.basename(path) == "aaa"
      assert File.read!(Path.join(path, "a.txt")) == "A"
    end)
  end

  test "snapshot falls back to first snapshot without refs" do
    root = System.tmp_dir!() |> Path.join("hub-test-#{System.unique_integer()}")
    make_snapshot!(root, "Org--Name", "zzz", [{"z.txt", "Z"}], false)
    make_snapshot!(root, "Org--Name", "aaa", [{"a.txt", "A"}], false)
    on_exit(fn -> File.rm_rf!(root) end)

    with_cache_root(root, fn ->
      assert {:ok, path} = Qwen.Hub.snapshot("Org/Name")
      assert Path.basename(path) == "aaa"
    end)
  end

  test "snapshot with missing ref commit falls back" do
    root = System.tmp_dir!() |> Path.join("hub-test-#{System.unique_integer()}")
    make_snapshot!(root, "Org--Name", "gone", [], true)
    File.rm_rf!(Path.join([root, "models--Org--Name", "snapshots", "gone"]))
    make_snapshot!(root, "Org--Name", "present", [{"p.txt", "P"}], false)
    on_exit(fn -> File.rm_rf!(root) end)

    with_cache_root(root, fn ->
      assert {:ok, path} = Qwen.Hub.snapshot("Org/Name")
      assert Path.basename(path) == "present"
    end)
  end

  test "snapshot when nothing cached" do
    root = System.tmp_dir!() |> Path.join("hub-test-#{System.unique_integer()}")
    File.mkdir_p!(root)
    on_exit(fn -> File.rm_rf!(root) end)

    with_cache_root(root, fn ->
      assert {:error, :not_cached} = Qwen.Hub.snapshot("Org/Name")
    end)
  end

  test "locate requires all files" do
    root = System.tmp_dir!() |> Path.join("hub-test-#{System.unique_integer()}")
    make_snapshot!(root, "Org--Name", "c0", [{"a.txt", "A"}])
    on_exit(fn -> File.rm_rf!(root) end)

    with_cache_root(root, fn ->
      assert {:ok, _} = Qwen.Hub.locate("Org/Name", ["a.txt"])

      assert {:error, :not_found} =
               Qwen.Hub.locate("Org/Name", ["a.txt", "b.txt"])
    end)
  end

  test "ensure returns cached snapshot without network" do
    root = System.tmp_dir!() |> Path.join("hub-test-#{System.unique_integer()}")
    make_snapshot!(root, "Org--Name", "c0", [{"a.txt", "A"}])
    on_exit(fn -> File.rm_rf!(root) end)

    with_cache_root(root, fn ->
      assert {:ok, path} = Qwen.Hub.ensure("Org/Name", ["a.txt"])
      assert Path.basename(path) == "c0"
    end)
  end
end
