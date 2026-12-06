defmodule AgentTui.Composer do
  alias AgentTui.{Component, Env, Tui, Theme, Utils}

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

  def init(opts \\ []) do
    %__MODULE__{
      child: Keyword.get(opts, :child),
      footer_left: Keyword.get(opts, :footer_left, fn _env -> "" end),
      footer_right: Keyword.get(opts, :footer_right, fn _env -> "" end),
      padding_x: Keyword.get(opts, :padding_x, 1),
      padding_right: Keyword.get(opts, :padding_right, 0),
      padding_y: Keyword.get(opts, :padding_y, 0),
      footer_gap: Keyword.get(opts, :footer_gap, 0),
      margin_bottom: Keyword.get(opts, :margin_bottom, 0),
      margin_style: Keyword.get(opts, :margin_style, Theme.default_style()),
      margin_x: Keyword.get(opts, :margin_x, 0)
    }
  end

  def new(tui, opts \\ []), do: Tui.register(tui, __MODULE__, opts)

  def set_child(component, child) do
    Component.update(component, &%{&1 | child: child})
  end

  def set_footer(component, left, right) do
    Component.update(component, &%{&1 | footer_left: left, footer_right: right})
  end

  def render(state, width, %Env{} = env) do
    width = max(1, width)
    margin = min(state.margin_x, max(0, div(width - 1, 2)))
    panel_width = max(1, width - margin * 2)
    trailing = state.padding_x + state.padding_right
    inner_width = max(1, panel_width - state.padding_x * 2 - trailing - 2)

    pad = String.duplicate(" ", state.padding_x)
    right_pad = String.duplicate(" ", state.padding_right)

    child_lines =
      case state.child do
        %Component{} = child ->
          Env.render_component(env, child, inner_width)

        nil ->
          [""]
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

    footer_width =
      max(1, panel_width - state.padding_x - 2 - state.padding_right)

    footer = pad <> "  " <> footer_text(state, env, footer_width)
    blank_row = String.duplicate(" ", panel_width)
    blank = List.duplicate(blank_row, state.padding_y)
    footer_blank = List.duplicate(blank_row, state.footer_gap)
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
          Theme.paint_line(state.margin_style, panel_width, blank_row) <> left,
        state.margin_bottom
      )

    {block_rows ++ margin_rows, state}
  end

  defp footer_text(state, env, width) do
    right = fit(state.footer_right.(env), width)
    right_width = Utils.visible_width(right)

    left_width =
      max(0, width - right_width - if(right_width > 0, do: 1, else: 0))

    left = fit(state.footer_left.(env), left_width)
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
