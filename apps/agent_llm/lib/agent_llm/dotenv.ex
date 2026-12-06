defmodule AgentLlm.Dotenv do
  @moduledoc false

  @spec parse(binary()) :: [{binary(), binary()}]
  def parse(content) do
    content
    |> String.split("\n")
    |> Enum.flat_map(&parse_line/1)
  end

  @spec load(keyword()) :: [{binary(), binary()}]
  def load(opts \\ []) do
    path = Keyword.get(opts, :path, ".env")

    case File.read(path) do
      {:ok, content} -> parse(content)
      {:error, _reason} -> []
    end
  end

  defp parse_line(line) do
    line = String.trim(line)

    if line == "" or String.starts_with?(line, "#") do
      []
    else
      line
      |> String.replace_prefix("export", "")
      |> String.trim()
      |> split_assignment()
    end
  end

  defp split_assignment(line) do
    case String.split(line, "=", parts: 2) do
      [key, value] ->
        key = String.trim(key)

        if key == "" do
          []
        else
          [{key, value |> String.trim() |> strip_quotes()}]
        end

      [_without_equals] ->
        []
    end
  end

  defp strip_quotes(value) do
    len = byte_size(value)

    if len >= 2 do
      first = binary_part(value, 0, 1)
      last = binary_part(value, len - 1, 1)

      if (first == "\"" and last == "\"") or (first == "'" and last == "'") do
        binary_part(value, 1, len - 2)
      else
        value
      end
    else
      value
    end
  end
end
