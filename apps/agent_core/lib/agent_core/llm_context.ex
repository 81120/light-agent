defmodule AgentCore.LlmContext do
  @moduledoc false

  @enforce_keys [:messages, :tools]
  defstruct [:messages, :tools]
end
