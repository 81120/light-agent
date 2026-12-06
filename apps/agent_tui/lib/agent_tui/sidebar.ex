defmodule AgentTui.Sidebar do
  alias AgentTui.{Env, Tui, Theme, Utils}

  defmodule SidebarData do
    @enforce_keys [
      :title,
      :context_tokens,
      :context_window,
      :cost_usd,
      :tools,
      :session,
      :workspace,
      :version
    ]

    defstruct [
      :title,
      :context_tokens,
      :context_window,
      :cost_usd,
      :tools,
      :session,
      :workspace,
      :version
    ]
  end

  defstruct padding_x: 2, padding_y: 1, get_data: nil

  def init(opts \\ []) do
    %__MODULE__{
      padding_x: Keyword.get(opts, :padding_x, 2),
      padding_y: Keyword.get(opts, :padding_y, 1),
      get_data: Keyword.fetch!(opts, :get_data)
    }
  end

  def new(tui, get_data, opts \\ []) do
    Tui.register(tui, __MODULE__, Keyword.put(opts, :get_data, get_data))
  end

  def render(state, width, %Env{} = env) do
    width = max(1, width)
    content_width = max(1, width - state.padding_x * 2)
    data = state.get_data.(env)
    left = String.duplicate(" ", state.padding_x)

    render_line = fn text ->
      pad_line(left <> trunc_line(text, content_width), width)
    end

    title_text =
      if String.trim(data.title) == "",
        do: "New session",
        else: String.trim(data.title)

    title =
      Theme.bold(title_text)
      |> Utils.wrap_text_with_ansi(content_width)
      |> Enum.take(3)

    percent = percent_used(data.context_tokens, data.context_window)

    shown = Enum.take(data.tools, 6)
    extra = length(data.tools) - length(shown)

    tools =
      (Enum.map(shown, fn name -> Theme.green("● ") <> name end) ++
         if(extra > 0, do: [Theme.dim("+#{extra} more")], else: []))
      |> case do
        [] -> [Theme.dim("none")]
        rows -> rows
      end

    session_line =
      if String.trim(data.session) == "",
        do: [],
        else: [render_line.(Theme.dim(data.session))]

    body =
      Enum.map(title, render_line) ++
        [
          render_line.(""),
          render_line.(Theme.bold("Context")),
          render_line.(
            format_tokens(data.context_tokens) <> Theme.dim(" tokens")
          ),
          render_line.(Integer.to_string(percent) <> Theme.dim("% used")),
          render_line.(format_cost(data.cost_usd) <> Theme.dim(" spent")),
          render_line.(""),
          render_line.(Theme.bold("Session"))
        ] ++
        session_line ++
        [
          render_line.(""),
          render_line.(Theme.bold("Tools"))
        ] ++
        Enum.map(tools, render_line) ++
        [
          render_line.(""),
          render_line.(Theme.bold("Workspace")),
          render_line.(Theme.dim(data.workspace)),
          render_line.(""),
          render_line.(Theme.accent("/help") <> Theme.dim(" view docs")),
          render_line.(""),
          render_line.(
            Theme.green("● ") <> Theme.dim("baymax " <> data.version)
          ),
          render_line.("")
        ]

    top = List.duplicate(render_line.(""), state.padding_y)
    {top ++ body, state}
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

  def format_cost(cost), do: "$" <> :erlang.float_to_binary(cost, decimals: 2)

  defp pad_line(line, width) do
    visible = Utils.visible_width(line)

    if visible >= width,
      do: line,
      else: line <> String.duplicate(" ", width - visible)
  end

  defp trunc_line(line, width) do
    if Utils.visible_width(line) <= width,
      do: line,
      else: Utils.truncate_to_width(line, width, ellipsis: "…")
  end
end
