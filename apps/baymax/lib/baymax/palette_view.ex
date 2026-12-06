defmodule Baymax.PaletteView do
  @moduledoc false

  alias AgentTui.{Component, Env, Keybindings, Keys, SelectList, Tui}

  defstruct [:filter, :list]

  def init(opts) do
    %__MODULE__{
      filter: Keyword.fetch!(opts, :filter),
      list: Keyword.fetch!(opts, :list)
    }
  end

  def new(tui, filter, list) do
    Tui.register(tui, __MODULE__, filter: filter, list: list)
  end

  def filter(component), do: Component.state(component).filter

  def list(component), do: Component.state(component).list

  def handle_input(s, data, %Env{} = env) do
    if select_key?(data) do
      Env.handle_input(env, s.list, data)
    else
      Env.handle_input(env, s.filter, data)

      value = Env.component_state(env, s.filter).value

      Env.update_component(env, s.list, &SelectList.set_filter_state(&1, value))
    end

    s
  end

  def render(s, width, %Env{} = env) do
    filter_lines = Env.render_component(env, s.filter, width)
    list_lines = Env.render_component(env, s.list, width)
    {filter_lines ++ list_lines, s}
  end

  defp select_key?(data) do
    Keybindings.matches(data, "tui.select.up") ||
      Keybindings.matches(data, "tui.select.down") ||
      Keybindings.matches(data, "tui.select.confirm") ||
      Keybindings.matches(data, "tui.select.cancel") ||
      Keys.matches_key(data, "pageup") ||
      Keys.matches_key(data, "pagedown")
  end
end
