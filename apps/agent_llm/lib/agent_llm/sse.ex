defmodule AgentLlm.Sse do
  @moduledoc false

  @enforce_keys [:remainder]
  defstruct [:remainder]

  def new do
    %__MODULE__{remainder: ""}
  end

  def feed(%__MODULE__{} = sse, data) do
    {lines, [remainder]} =
      (sse.remainder <> data)
      |> String.split("\n")
      |> Enum.split(-1)

    {lines, %__MODULE__{sse | remainder: remainder}}
  end
end
