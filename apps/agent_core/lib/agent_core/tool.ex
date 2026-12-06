defmodule AgentCore.Tool do
  @moduledoc false

  @enforce_keys [
    :name,
    :label,
    :description,
    :parameters,
    :execute,
    :execution_mode
  ]
  defstruct [
    :name,
    :label,
    :description,
    :parameters,
    :execute,
    :execution_mode
  ]
end
