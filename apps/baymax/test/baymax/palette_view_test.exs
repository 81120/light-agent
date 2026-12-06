defmodule Baymax.PaletteViewTest do
  use ExUnit.Case, async: true

  alias AgentTui.{Input, SelectList}
  alias AgentTui.SelectList.{SelectItem, SelectListTheme}
  alias Baymax.PaletteView

  defp make_palette do
    filter = Input.new()

    list =
      SelectList.new(
        [
          %SelectItem{
            si_value: "/help",
            si_label: "/help",
            si_description: "show keyboard and command help"
          },
          %SelectItem{
            si_value: "/clear",
            si_label: "/clear",
            si_description: "clear the conversation"
          },
          %SelectItem{
            si_value: "/quit",
            si_label: "/quit",
            si_description: "quit baymax"
          }
        ],
        5,
        %SelectListTheme{
          sl_selected_prefix: &Function.identity/1,
          sl_selected_text: &Function.identity/1,
          sl_description: &Function.identity/1,
          sl_scroll_info: &Function.identity/1,
          sl_no_match: &Function.identity/1
        }
      )

    palette = PaletteView.new(filter, list)
    {filter, list, palette}
  end

  defp selected_value(list) do
    case SelectList.get_selected_item(list) do
      %SelectItem{} = item -> item.si_value
      nil -> nil
    end
  end

  test "render and input routing" do
    {filter, list, palette} = make_palette()

    lines = PaletteView.render(palette, 60)
    assert length(lines) == 4
    assert String.starts_with?(Enum.at(lines, 1), "→ /help")

    PaletteView.handle_input(palette, "\e[B")
    assert selected_value(list) == "/clear"

    PaletteView.handle_input(palette, "/")
    PaletteView.handle_input(palette, "h")
    PaletteView.handle_input(palette, "e")
    assert Input.get_value(filter) == "/he"
    assert selected_value(list) == "/help"
  end
end
