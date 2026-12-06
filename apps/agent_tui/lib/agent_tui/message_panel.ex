defmodule AgentTui.MessagePanel do
  alias AgentTui.{Component, Env, Tui, Theme, Utils}

  defstruct child: nil,
            rail_color: nil,
            background: nil,
            gap_style: nil,
            padding_x: 2,
            padding_y: 1,
            margin_bottom: 1

  def init(opts \\ []) do
    %__MODULE__{
      child: Keyword.get(opts, :child),
      rail_color: Keyword.get(opts, :rail_color, Theme.accent_color()),
      background: Keyword.get(opts, :background, Theme.panel_bg_color()),
      gap_style: Keyword.get(opts, :gap_style, Theme.default_style()),
      padding_x: Keyword.get(opts, :padding_x, 2),
      padding_y: Keyword.get(opts, :padding_y, 1),
      margin_bottom: Keyword.get(opts, :margin_bottom, 1)
    }
  end

  def new(tui, opts \\ []), do: Tui.register(tui, __MODULE__, opts)

  def set_child(component, child) do
    Component.update(component, &%{&1 | child: child})
  end

  def render(state, width, %Env{} = env) do
    width = max(2, width)
    body_width = width - 1
    inner_width = max(1, body_width - state.padding_x * 2)

    child_lines =
      case state.child do
        %Component{} = child ->
          Env.render_component(env, child, inner_width)

        nil ->
          [""]
      end

    blanks = List.duplicate("", state.padding_y)
    lines = blanks ++ child_lines ++ blanks
    rail = Theme.fg(state.rail_color, Theme.bg(state.background, "▌"))
    pad = String.duplicate(" ", state.padding_x)
    body_style = Theme.default_fg() <> Theme.bg_code(state.background)

    body_lines =
      Enum.map(lines, fn text ->
        rail <>
          Theme.paint_line(
            body_style,
            body_width,
            pad <> fit(text, inner_width)
          )
      end)

    gap =
      List.duplicate(
        Theme.paint_line(state.gap_style, width, ""),
        state.margin_bottom
      )

    {body_lines ++ gap, state}
  end

  defp fit(line, width) do
    if Utils.visible_width(line) <= width,
      do: line,
      else: Utils.truncate_to_width(line, width, ellipsis: "…")
  end
end
