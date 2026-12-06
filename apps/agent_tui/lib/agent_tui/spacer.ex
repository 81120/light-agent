defmodule AgentTui.Spacer do
  alias AgentTui.{Component, Ref}

  defstruct lines: 1

  def new(opts \\ []) do
    Component.new(__MODULE__, %__MODULE__{lines: Keyword.get(opts, :lines, 1)})
  end

  def set_lines(component, n) do
    Ref.update(component.ref, fn state -> %{state | lines: n} end)
  end

  def render(component, _width) do
    n =
      component
      |> Component.state()
      |> Map.fetch!(:lines)

    List.duplicate("", n)
  end
end
