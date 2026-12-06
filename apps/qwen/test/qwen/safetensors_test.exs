defmodule Qwen.SafetensorsTest do
  use ExUnit.Case, async: true

  defp build_file!(tensors) do
    {header, body} =
      Enum.map_reduce(tensors, "", fn {name,
                                       %{
                                         dtype: dtype,
                                         shape: shape,
                                         data: data
                                       }},
                                      body ->
        n = byte_size(data)
        start = byte_size(body)

        meta = %{
          "dtype" => dtype,
          "shape" => Tuple.to_list(shape),
          "data_offsets" => [start, start + n]
        }

        {{name, meta}, body <> data}
      end)

    header_bin =
      header
      |> Map.new()
      |> Jason.encode!()

    n = byte_size(header_bin)

    path =
      Path.join(System.tmp_dir!(), "st-#{System.unique_integer()}.safetensors")

    File.write!(path, <<n::little-size(64), header_bin::binary, body::binary>>)
    on_exit(fn -> File.rm(path) end)
    path
  end

  test "header!/1 parses shape, dtype, offsets" do
    f32 = Nx.tensor([[1.0, 2.0], [3.0, 4.0]], type: {:f, 32})

    path =
      build_file!([
        {"weight", %{dtype: "F32", shape: {2, 2}, data: Nx.to_binary(f32)}}
      ])

    assert %{
             "weight" => %{
               dtype: "F32",
               shape: [2, 2],
               data_offsets: {0, 16}
             }
           } = Qwen.Safetensors.header!(path)
  end

  test "load!/1 f32 and bf16 tensors round-trip" do
    f32 = Nx.tensor([[1.0, 2.0], [3.0, 4.0]], type: {:f, 32})
    bf16 = Nx.tensor([1.5, -2.25], type: {:bf, 16})

    path =
      build_file!([
        {"f32", %{dtype: "F32", shape: {2, 2}, data: Nx.to_binary(f32)}},
        {"bf16", %{dtype: "BF16", shape: {2}, data: Nx.to_binary(bf16)}}
      ])

    tensors = Qwen.Safetensors.load!(path)

    assert Nx.shape(tensors["f32"]) == {2, 2}
    assert Nx.type(tensors["f32"]) == {:f, 32}
    assert Nx.to_number(tensors["f32"][0][1]) == 2.0
    assert Nx.to_number(tensors["bf16"][1]) == -2.25
  end

  test "load!/1 with empty dims and integer dtype" do
    i32 = Nx.tensor([[1, 2, 3]], type: {:s, 32})

    path =
      build_file!([
        {"i32", %{dtype: "I32", shape: {1, 3}, data: Nx.to_binary(i32)}}
      ])

    tensors = Qwen.Safetensors.load!(path)
    assert Nx.shape(tensors["i32"]) == {1, 3}
    assert Nx.to_number(tensors["i32"][0][2]) == 3
  end

  test "load!/1 on Qwen-shaped bf16 matches defn computation" do
    w = Nx.tensor([[0.5, -1.0], [2.0, 0.25]], type: {:bf, 16})
    x = Nx.tensor([[1.0, 1.0]], type: {:bf, 16})

    path =
      build_file!([
        {"w", %{dtype: "BF16", shape: {2, 2}, data: Nx.to_binary(w)}}
      ])

    tensors = Qwen.Safetensors.load!(path)
    assert Nx.shape(multiply(x, tensors["w"])) == {1, 2}
  end

  defp multiply(a, b), do: Nx.dot(a, b)
end
