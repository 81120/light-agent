defmodule AgentCore.Signal do
  defstruct [:ref]

  def create do
    %__MODULE__{ref: :atomics.new(1, [])}
  end

  def abort(%__MODULE__{ref: ref}) do
    :atomics.put(ref, 1, 1)
    :ok
  end

  def aborted?(%__MODULE__{ref: ref}) do
    :atomics.get(ref, 1) != 0
  end
end
