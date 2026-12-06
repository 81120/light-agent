defmodule Qwen.Safetensors do
  @moduledoc """
  Reader for the safetensors format.

  A safetensors file is an 8-byte little-endian header length,
  followed by a JSON header, followed by the raw tensor bodies
  addressed by `data_offsets` into the remainder of the file. This
  module parses the header and materializes tensors on the given Nx
  backend (default `Nx.BinaryBackend`).
  """

  alias Nx.Tensor

  @dtypes %{
    "F64" => {:f, 64},
    "F32" => {:f, 32},
    "F16" => {:f, 16},
    "BF16" => {:bf, 16},
    "I64" => {:s, 64},
    "I32" => {:s, 32},
    "I16" => {:s, 16},
    "I8" => {:s, 8},
    "U8" => {:u, 8},
    "BOOL" => {:u, 8}
  }

  @doc """
  Parses the JSON header of `path`, returning a map from tensor
  name to `%{dtype: String.t(), shape: [pos_integer], data_offsets: {start, stop}}`.
  """
  @spec header!(String.t()) :: %{
          optional(String.t()) => %{
            dtype: String.t(),
            shape: [pos_integer()],
            data_offsets: {non_neg_integer(), non_neg_integer()}
          }
        }
  def header!(path) do
    {:ok, device} = File.open(path, [:read, :binary])
    <<n::little-size(64)>> = IO.binread(device, 8)
    header_bin = IO.binread(device, n)
    File.close(device)

    header_bin
    |> Jason.decode!()
    |> Map.delete("__metadata__")
    |> Map.new(fn {name, meta} ->
      {name,
       %{
         dtype: meta["dtype"],
         shape: meta["shape"],
         data_offsets: List.to_tuple(meta["data_offsets"])
       }}
    end)
  end

  @doc """
  Loads every tensor of the safetensors file at `path` onto
  `backend`, as a map from tensor name to `%Nx.Tensor{}`.
  """
  @spec load!(String.t(), keyword()) :: %{optional(String.t()) => Tensor.t()}
  def load!(path, opts \\ []) do
    backend = opts[:backend] || Nx.BinaryBackend

    with {:ok, bin} <- File.read(path) do
      <<n::little-size(64), rest::binary>> = bin
      <<header_bin::binary-size(^n), body::binary>> = rest

      header_bin
      |> Jason.decode!()
      |> Map.delete("__metadata__")
      |> Map.new(fn {name, meta} ->
        {name, tensor!(name, meta, body, backend)}
      end)
    else
      {:error, reason} ->
        raise ArgumentError,
              "Safetensors.load!: cannot read #{path} (#{inspect(reason)})"
    end
  end

  defp tensor!(name, meta, body, backend) do
    case Map.fetch(@dtypes, meta["dtype"]) do
      {:ok, dtype} ->
        shape = List.to_tuple(meta["shape"])
        {start, stop} = List.to_tuple(meta["data_offsets"])

        body
        |> binary_part(start, stop - start)
        |> Nx.from_binary(dtype, backend: backend)
        |> Nx.reshape(shape)

      :error ->
        raise ArgumentError,
              "Safetensors.load!: unsupported dtype " <>
                "#{inspect(meta["dtype"])} for tensor #{inspect(name)}"
    end
  end
end
