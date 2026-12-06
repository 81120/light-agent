defmodule AgentTui.MessagePanel do
  alias AgentTui.{Component, Ref, Theme, Utils}

  defstruct child: nil,
            rail_color: nil,
            background: nil,
            gap_style: nil,
            padding_x: 2,
            padding_y: 1,
            margin_bottom: 1

  def new(opts \\ []) do
    Component.new(__MODULE__, %__MODULE__{
      child: Keyword.get(opts, :child),
      rail_color: Keyword.get(opts, :rail_color, Theme.accent_color()),
      background: Keyword.get(opts, :background, Theme.panel_bg_color()),
      gap_style: Keyword.get(opts, :gap_style, Theme.default_style()),
      padding_x: Keyword.get(opts, :padding_x, 2),
      padding_y: Keyword.get(opts, :padding_y, 1),
      margin_bottom: Keyword.get(opts, :margin_bottom, 1)
    })
  end

  def set_child(component, child) do
    Ref.update(component.ref, fn s -> %{s | child: child} end)
  end

  def invalidate(component) do
    case Component.state(component).child do
      %Component{} = c -> Component.invalidate(c)
      nil -> :ok
    end
  end

  def render(component, width) do
    s = Component.state(component)
    width = max(2, width)
    body_width = width - 1
    inner_width = max(1, body_width - s.padding_x * 2)

    child_lines =
      case s.child do
        %Component{} = c -> Component.render(c, inner_width)
        nil -> [""]
      end

    blanks = List.duplicate("", s.padding_y)
    lines = blanks ++ child_lines ++ blanks
    rail = Theme.fg(s.rail_color, Theme.bg(s.background, "▌"))
    pad = String.duplicate(" ", s.padding_x)
    body_style = Theme.default_fg() <> Theme.bg_code(s.background)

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
        Theme.paint_line(s.gap_style, width, ""),
        s.margin_bottom
      )

    body_lines ++ gap
  end

  defp fit(line, width) do
    if Utils.visible_width(line) <= width,
      do: line,
      else: Utils.truncate_to_width(line, width, ellipsis: "…")
  end
end
