defmodule AgentTui.Composer do
  alias AgentTui.{Component, Ref, Theme, Utils}

  defstruct child: nil,
            footer_left: nil,
            footer_right: nil,
            padding_x: 1,
            padding_right: 0,
            padding_y: 0,
            footer_gap: 0,
            margin_bottom: 0,
            margin_style: nil,
            margin_x: 0

  def new(opts \\ []) do
    Component.new(__MODULE__, %__MODULE__{
      child: Keyword.get(opts, :child),
      footer_left: Keyword.get(opts, :footer_left, fn -> "" end),
      footer_right: Keyword.get(opts, :footer_right, fn -> "" end),
      padding_x: Keyword.get(opts, :padding_x, 1),
      padding_right: Keyword.get(opts, :padding_right, 0),
      padding_y: Keyword.get(opts, :padding_y, 0),
      footer_gap: Keyword.get(opts, :footer_gap, 0),
      margin_bottom: Keyword.get(opts, :margin_bottom, 0),
      margin_style: Keyword.get(opts, :margin_style, Theme.default_style()),
      margin_x: Keyword.get(opts, :margin_x, 0)
    })
  end

  def set_child(component, child) do
    Ref.update(component.ref, fn s -> %{s | child: child} end)
  end

  def set_footer(component, left, right) do
    Ref.update(component.ref, fn s ->
      %{s | footer_left: left, footer_right: right}
    end)
  end

  def invalidate(component) do
    case Component.state(component).child do
      %Component{} = c -> Component.invalidate(c)
      nil -> :ok
    end
  end

  def render(component, width) do
    s = Component.state(component)
    width = max(1, width)
    margin = min(s.margin_x, max(0, div(width - 1, 2)))
    panel_width = max(1, width - margin * 2)
    trailing = s.padding_x + s.padding_right
    inner_width = max(1, panel_width - s.padding_x * 2 - trailing - 2)
    pad = String.duplicate(" ", s.padding_x)
    right_pad = String.duplicate(" ", s.padding_right)

    child_lines =
      case s.child do
        %Component{} = c -> Component.render(c, inner_width)
        nil -> [""]
      end

    content =
      child_lines
      |> Enum.with_index()
      |> Enum.map(fn {line, i} ->
        prompt = if i == 0, do: Theme.accent("❯"), else: " "
        text = fit(line, inner_width)

        padding =
          String.duplicate(" ", max(0, inner_width - Utils.visible_width(text)))

        pad <> prompt <> " " <> pad <> text <> padding <> pad <> right_pad
      end)

    footer_width = max(1, panel_width - s.padding_x - 2 - s.padding_right)
    footer = pad <> "  " <> footer_text(s, footer_width)
    blank_row = String.duplicate(" ", panel_width)
    blank = List.duplicate(blank_row, s.padding_y)
    footer_blank = List.duplicate(blank_row, s.footer_gap)
    left = String.duplicate(" ", margin)

    block_rows =
      (blank ++ content ++ footer_blank ++ [footer] ++ blank)
      |> Enum.map(fn line ->
        line = Theme.paint_line(Theme.panel_style(), panel_width, line)
        left <> line <> left
      end)

    margin_rows =
      List.duplicate(
        left <>
          Theme.paint_line(s.margin_style, panel_width, blank_row) <> left,
        s.margin_bottom
      )

    block_rows ++ margin_rows
  end

  defp footer_text(s, width) do
    right = fit(s.footer_right.(), width)
    right_width = Utils.visible_width(right)

    left_width =
      max(0, width - right_width - if(right_width > 0, do: 1, else: 0))

    left = fit(s.footer_left.(), left_width)
    left_width = Utils.visible_width(left)
    gap = max(0, width - left_width - right_width)
    left <> String.duplicate(" ", gap) <> right
  end

  defp fit(line, width) do
    if Utils.visible_width(line) <= width,
      do: line,
      else: Utils.truncate_to_width(line, width, ellipsis: "…")
  end
end
