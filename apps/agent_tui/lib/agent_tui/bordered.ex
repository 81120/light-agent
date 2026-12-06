defmodule AgentTui.Bordered do
  alias AgentTui.{Component, Ref, Utils}

  defstruct child: nil,
            border_color: nil,
            padding_x: 1,
            padding_y: 0,
            title: nil

  def new(opts \\ []) do
    Component.new(__MODULE__, %__MODULE__{
      border_color: Keyword.get(opts, :border_color, fn s -> s end),
      padding_x: Keyword.get(opts, :padding_x, 1),
      padding_y: Keyword.get(opts, :padding_y, 0),
      title: Keyword.get(opts, :title)
    })
  end

  def set_child(component, child) do
    Ref.update(component.ref, fn state -> %{state | child: child} end)
  end

  def set_title(component, new_title) do
    Ref.update(component.ref, fn state ->
      if state.title == new_title do
        state
      else
        %{state | title: new_title}
      end
    end)
  end

  def set_border_color(component, color_fn) do
    Ref.update(component.ref, fn state -> %{state | border_color: color_fn} end)
  end

  def invalidate(component) do
    case Component.state(component).child do
      nil -> :ok
      child -> Component.invalidate(child)
    end
  end

  def render(component, width) do
    state = Component.state(component)

    case state.child do
      nil ->
        [render_top(state, width), render_bottom(state, width)]

      child ->
        inner_width = max(1, width - 2 - state.padding_x * 2)
        content = Component.render(child, inner_width)

        side = state.border_color.("│")
        pad = String.duplicate(" ", state.padding_x)

        render_content_line = fn line ->
          padded =
            if Utils.visible_width(line) < inner_width do
              line <>
                String.duplicate(" ", inner_width - Utils.visible_width(line))
            else
              Utils.slice_by_column(line, 0, inner_width, true)
            end

          side <> pad <> padded <> pad <> side
        end

        blank_row = side <> String.duplicate(" ", width - 2) <> side

        padding = List.duplicate(blank_row, state.padding_y)

        [
          render_top(state, width)
          | padding ++
              Enum.map(content, render_content_line) ++
              padding ++ [render_bottom(state, width)]
        ]
    end
  end

  defp render_top(state, width) do
    base = "╭" <> horizontal_repeat("─", width - 2) <> "╮"

    case state.title do
      t when is_binary(t) ->
        if String.trim(t) == "" do
          state.border_color.(base)
        else
          label = " " <> String.trim(t) <> " "
          label_width = byte_size(label)

          if width < label_width + 4 do
            state.border_color.(base)
          else
            state.border_color.(
              "╭─" <>
                label <>
                horizontal_repeat("─", width - 3 - label_width) <> "╮"
            )
          end
        end

      _ ->
        state.border_color.(base)
    end
  end

  defp render_bottom(state, width) do
    state.border_color.("╰" <> horizontal_repeat("─", width - 2) <> "╯")
  end

  defp horizontal_repeat(glyph, n) do
    String.duplicate(glyph, max(0, n))
  end
end
