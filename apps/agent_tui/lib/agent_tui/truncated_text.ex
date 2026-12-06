defmodule AgentTui.TruncatedText do
  alias AgentTui.{Component, Utils}

  defstruct text: "", padding_x: 0, padding_y: 0

  def new(text, opts \\ []) do
    Component.new(__MODULE__, %__MODULE__{
      text: text,
      padding_x: Keyword.get(opts, :padding_x, 0),
      padding_y: Keyword.get(opts, :padding_y, 0)
    })
  end

  def render(component, width) do
    state = Component.state(component)
    render_state(state, width)
  end

  defp render_state(state, width) do
    empty_line = String.duplicate(" ", width)

    top_padding = List.duplicate(empty_line, state.padding_y)

    available_width = max(1, width - state.padding_x * 2)

    single_line_text =
      case :binary.match(state.text, "\n") do
        {newline_index, _len} -> binary_part(state.text, 0, newline_index)
        :nomatch -> state.text
      end

    display_text = Utils.truncate_to_width(single_line_text, available_width)

    padding = String.duplicate(" ", state.padding_x)

    line_with_padding = padding <> display_text <> padding

    padding_needed =
      max(0, width - Utils.visible_width(line_with_padding))

    final_line = line_with_padding <> String.duplicate(" ", padding_needed)

    bottom_padding = List.duplicate(empty_line, state.padding_y)

    top_padding ++ [final_line] ++ bottom_padding
  end
end
