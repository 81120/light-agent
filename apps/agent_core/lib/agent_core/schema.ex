defmodule AgentCore.Schema do
  @moduledoc false

  def obj(fields, opts \\ []) do
    required = opts[:required] || []

    Map.merge(
      %{"type" => "object", "properties" => Map.new(fields)},
      if required == [] do
        %{}
      else
        %{"required" => Enum.map(required, & &1)}
      end
    )
  end

  def str(opts \\ []) do
    base(%{"type" => "string"}, opts)
    |> maybe_put("enum", opts[:enum] && Enum.map(opts[:enum], & &1))
  end

  def int(opts \\ []) do
    base(%{"type" => "integer"}, opts)
  end

  def number(opts \\ []) do
    base(%{"type" => "number"}, opts)
  end

  def boolean(opts \\ []) do
    base(%{"type" => "boolean"}, opts)
  end

  def array(item, opts \\ []) do
    base(%{"type" => "array", "items" => item}, opts)
  end

  defp base(schema, opts) do
    maybe_put(schema, "description", opts[:description])
  end

  defp maybe_put(schema, _key, nil), do: schema
  defp maybe_put(schema, key, value), do: Map.put(schema, key, value)
end
