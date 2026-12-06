defmodule AgentTui.Spacer do
  alias AgentTui.{Component, Tui}

  defstruct lines: 1

  def init(opts \\ []), do: %__MODULE__{lines: Keyword.get(opts, :lines, 1)}

  def new(tui, opts \\ []), do: Tui.register(tui, __MODULE__, opts)

  def set_lines(component, n),
    do: Component.update(component, &%{&1 | lines: n})

  def render(state, _width, _env), do: {List.duplicate("", state.lines), state}
end
