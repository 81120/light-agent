defmodule Baymax.PaletteView do
  @moduledoc false

  alias AgentTui.{Component, Input, Keybindings, Keys, SelectList}

  defstruct filter: nil, list: nil

  def new(filter, list) do
    Component.new(__MODULE__, %__MODULE__{filter: filter, list: list})
  end

  def handle_input(component, data) do
    s = Component.state(component)

    if Keybindings.matches(data, "tui.select.up") ||
         Keybindings.matches(data, "tui.select.down") ||
         Keybindings.matches(data, "tui.select.confirm") ||
         Keybindings.matches(data, "tui.select.cancel") ||
         Keys.matches_key(data, "pageup") ||
         Keys.matches_key(data, "pagedown") do
      SelectList.handle_input(s.list, data)
    else
      Input.handle_input(s.filter, data)
      SelectList.set_filter(s.list, Input.get_value(s.filter))
    end
  end

  def render(component, width) do
    s = Component.state(component)
    Input.render(s.filter, width) ++ SelectList.render(s.list, width)
  end
end
