defmodule AgentCore.BuiltinTools.ToolHelpers do
  @moduledoc false

  def string_arg(args, name) do
    case Map.fetch(args, name) do
      {:ok, value} when is_binary(value) ->
        value

      {:ok, _value} ->
        raise ArgumentError, "argument must be a string: #{name}"

      :error ->
        raise ArgumentError, "missing required argument: #{name}"
    end
  end

  def int_arg(args, name, default) do
    case Map.fetch(args, name) do
      {:ok, value} when is_integer(value) -> value
      {:ok, value} when is_float(value) -> trunc(value)
      _other -> default
    end
  end

  def resolve(cwd, path) do
    if cwd && Path.type(path) == :relative do
      Path.join(cwd, path)
    else
      path
    end
  end
end
