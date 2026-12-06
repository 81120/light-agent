defmodule AgentTui.StatusBar do
  alias AgentTui.{Component, Theme, Utils}

  defmodule StatusData do
    @enforce_keys [
      :st_working,
      :st_tokens,
      :st_context_window,
      :st_cost_usd,
      :st_hints
    ]
    defstruct [
      :st_working,
      :st_tokens,
      :st_context_window,
      :st_cost_usd,
      :st_hints
    ]
  end

  defstruct padding_x: 0, get_data: nil

  def new(get_data, opts \\ []) do
    Component.new(__MODULE__, %__MODULE__{
      padding_x: Keyword.get(opts, :padding_x, 0),
      get_data: get_data
    })
  end

  def render(component, width) do
    s = Component.state(component)
    width = max(1, width)
    padding = min(s.padding_x, max(0, div(width - 1, 2)))
    content_width = max(1, width - padding * 2)
    data = s.get_data.()

    state =
      if data.st_working,
        do: Theme.accent("● Working"),
        else: Theme.green("● Ready")

    usage =
      "#{format_tokens(data.st_tokens)} (#{percent_used(data.st_tokens, data.st_context_window)}%)"

    left =
      state <>
        "  " <>
        Theme.dim(usage) <> "  " <> Theme.dim(format_cost(data.st_cost_usd))

    right = Theme.dim(data.st_hints)
    left_width = Utils.visible_width(left)
    right_width = Utils.visible_width(right)

    line =
      cond do
        left_width + 1 + right_width <= content_width ->
          left <>
            String.duplicate(" ", content_width - left_width - right_width) <>
            right

        right_width + 1 <= content_width ->
          Utils.truncate_to_width(left, content_width - right_width - 1,
            ellipsis: "…"
          ) <>
            " " <> right

        true ->
          Utils.truncate_to_width(right, content_width, ellipsis: "…")
      end

    margin = String.duplicate(" ", padding)
    [Theme.paint_line(Theme.panel_alt_style(), width, margin <> line <> margin)]
  end

  def format_tokens(n) do
    cond do
      n >= 1_000_000 ->
        :erlang.float_to_binary(n / 1_000_000, decimals: 1) <> "M"

      n >= 1_000 ->
        :erlang.float_to_binary(n / 1_000, decimals: 1) <> "K"

      true ->
        Integer.to_string(n)
    end
  end

  def percent_used(_tokens, context_window) when context_window <= 0, do: 0

  def percent_used(tokens, context_window),
    do: div(tokens * 100, context_window)

  def format_cost(cost),
    do: :erlang.float_to_binary(cost, decimals: 2) |> format_cost_sign()

  defp format_cost_sign(s), do: "$" <> s
end
