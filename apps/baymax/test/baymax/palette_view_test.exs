defmodule Baymax.PaletteViewTest do
  use ExUnit.Case, async: true

  alias AgentTui.{Component, Input, SelectList, Tui, VirtualTerminal}
  alias AgentTui.SelectList.{SelectItem, SelectListTheme}
  alias Baymax.PaletteView

  defp make_palette do
    {:ok, vt} = VirtualTerminal.start_link(80, 24)
    {:ok, tui} = Tui.start_link(vt)

    items = [
      %SelectItem{
        value: "/help",
        label: "/help",
        description: "show keyboard and command help"
      },
      %SelectItem{
        value: "/clear",
        label: "/clear",
        description: "clear the conversation"
      },
      %SelectItem{
        value: "/quit",
        label: "/quit",
        description: "quit baymax"
      }
    ]

    theme = %SelectListTheme{
      selected_prefix: &Function.identity/1,
      selected_text: &Function.identity/1,
      description: &Function.identity/1,
      scroll_info: &Function.identity/1,
      no_match: &Function.identity/1
    }

    filter = Input.new(tui)
    list = SelectList.new(tui, items, 5, theme)
    palette = PaletteView.new(tui, filter, list)
    {filter, list, palette}
  end

  defp selected_value(list) do
    case SelectList.get_selected_item(list) do
      %SelectItem{} = item -> item.value
      nil -> nil
    end
  end

  test "render and input routing" do
    {filter, list, palette} = make_palette()

    lines = Component.render(palette, 60)
    assert length(lines) == 4
    assert String.starts_with?(Enum.at(lines, 1), "→ /help")

    Component.handle_input(palette, "\e[B")
    assert selected_value(list) == "/clear"

    Component.handle_input(palette, "/")
    Component.handle_input(palette, "h")
    Component.handle_input(palette, "e")
    assert Input.get_value(filter) == "/he"
    assert selected_value(list) == "/help"
  end
end
