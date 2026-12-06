defmodule Baymax.Transcript do
  @moduledoc false

  alias AgentCore.Message
  alias AgentCore.Message.AssistantMessage

  alias AgentTui.{
    Box,
    Markdown,
    MessagePanel,
    ScrollView,
    Spacer,
    Text,
    Theme,
    Tui
  }

  alias Baymax.Fmt

  defstruct [
    :container,
    :scroll_state,
    :tui,
    :current,
    :thought_buf,
    :thought_line,
    :thought_body,
    thought_start: 0.0,
    tool_components: %{}
  ]

  def new(tui, scroll_state, bg_fn \\ nil) do
    container = Box.new(tui, padding_x: 2, padding_y: 1, bg_fn: bg_fn)

    t = %__MODULE__{
      container: container,
      scroll_state: scroll_state,
      tui: tui
    }

    add_welcome(t)
    t
  end

  def container(t), do: t.container

  def scroll_to_end(t) do
    ScrollView.scroll_to_end(t.scroll_state)
    Tui.request_render(t.tui)
  end

  def show_help(t) do
    Box.add_child(t.container, Spacer.new(t.tui, lines: 1))
    add_markdown(t, help_text())
    scroll_to_end(t)
    t
  end

  def reset(t) do
    Box.clear(t.container)
    t = reset_streaming(t)
    add_welcome(t)
    scroll_to_end(t)
    t
  end

  def add_user_message(t, prompt) do
    line =
      Text.new(t.tui,
        text_value: Fmt.blue("› ") <> prompt,
        padding_x: 0,
        padding_y: 0
      )

    panel =
      MessagePanel.new(t.tui,
        child: line,
        rail_color: Theme.blue_color(),
        gap_style: Theme.panel_alt_style()
      )

    Box.add_child(t.container, panel)
    scroll_to_end(t)
    t
  end

  def add_error(t, message) do
    line = Text.new(t.tui, text_value: message, padding_x: 0, padding_y: 0)

    panel =
      MessagePanel.new(t.tui,
        child: line,
        rail_color: Theme.red_color(),
        gap_style: Theme.panel_alt_style()
      )

    Box.add_child(t.container, panel)
    t
  end

  def add_aborted(t), do: add_error(t, Fmt.red("⚠ aborted"))

  def reset_streaming(t) do
    %{t | current: nil, thought_buf: nil, thought_line: nil, thought_body: nil}
  end

  def handle_event(
        t,
        {:message_update, _message, {:text_delta, _index, delta, _partial}}
      ) do
    {t, buf, md} = ensure_text_component(t)
    buf = buf <> delta
    Markdown.set_text(md, buf)
    Tui.request_render(t.tui)
    %{t | current: %{buf: buf, md: md}}
  end

  def handle_event(
        t,
        {:message_update, _message, {:thinking_start, _index, _partial}}
      ) do
    case t do
      %__MODULE__{thought_line: nil} ->
        line = Text.new(t.tui, padding_x: 0, padding_y: 0)
        Text.set_text(line, Fmt.yellow("✻") <> Fmt.dim(" Thinking…"))
        body = Text.new(t.tui, padding_x: 0, padding_y: 0)

        Box.add_child(t.container, line)
        Box.add_child(t.container, body)
        Box.add_child(t.container, Spacer.new(t.tui, lines: 1))
        Tui.request_render(t.tui)

        %{
          t
          | thought_buf: "",
            thought_line: line,
            thought_body: body,
            thought_start: Message.now()
        }

      %__MODULE__{} ->
        t
    end
  end

  def handle_event(
        t,
        {:message_update, _message, {:thinking_delta, _index, delta, _partial}}
      ) do
    case t do
      %__MODULE__{thought_buf: nil} ->
        t

      %__MODULE__{thought_body: nil} ->
        t

      %__MODULE__{} = t ->
        buf = t.thought_buf <> delta
        Text.set_text(t.thought_body, Fmt.dim(buf))
        Tui.request_render(t.tui)
        %{t | thought_buf: buf}
    end
  end

  def handle_event(
        t,
        {:message_update, _message, {:thinking_end, _index, _content, _partial}}
      ) do
    case t do
      %__MODULE__{thought_line: nil} ->
        t

      %__MODULE{} = t ->
        duration = Message.now() - t.thought_start

        Text.set_text(
          t.thought_line,
          Fmt.yellow("✻") <>
            Fmt.dim(" Thought (" <> Fmt.format_short_duration(duration) <> ")")
        )

        Tui.request_render(t.tui)
        reset_streaming(t)
    end
  end

  def handle_event(t, {:tool_execution_start, tool_call_id, tool_name, _args}) do
    t = %{t | current: nil}

    line = Text.new(t.tui, padding_x: 0, padding_y: 0)
    Text.set_text(line, Fmt.accent("⏺ " <> tool_name) <> Fmt.dim(" running…"))

    Box.add_child(t.container, line)
    Tui.request_render(t.tui)

    %{t | tool_components: Map.put(t.tool_components, tool_call_id, line)}
  end

  def handle_event(
        t,
        {:tool_execution_end, tool_call_id, tool_name, _result, is_error,
         duration_ms}
      ) do
    case Map.get(t.tool_components, tool_call_id) do
      nil ->
        t

      line ->
        ms_text =
          if is_integer(duration_ms), do: " (#{duration_ms}ms)", else: ""

        marker =
          if is_error,
            do: Fmt.red("✗ " <> tool_name),
            else: Fmt.green("✓ " <> tool_name)

        Text.set_text(line, marker <> Fmt.dim(ms_text))
        Tui.request_render(t.tui)

        %{t | tool_components: Map.delete(t.tool_components, tool_call_id)}
    end
  end

  def handle_event(t, {:message_end, %AssistantMessage{} = message}) do
    case message.stop_reason do
      reason when reason in [:error, :aborted] ->
        label = if message.stop_reason == :aborted, do: "aborted", else: "error"
        text = "⚠ " <> (message.error_message || label)

        t =
          case t.current do
            %{md: md} ->
              Markdown.set_text(md, Fmt.red(text))
              t

            nil ->
              add_error(t, Fmt.red(text))
          end

        t = reset_streaming(t)
        Tui.request_render(t.tui)
        t

      _other ->
        reset_streaming(t)
    end
  end

  def handle_event(t, _event), do: t

  defp add_welcome(t) do
    add_markdown(t, welcome_text())
    Box.add_child(t.container, Spacer.new(t.tui, lines: 1))
  end

  defp add_markdown(t, text) do
    md = Markdown.new(t.tui, text_value: text)
    Box.add_child(t.container, md)
  end

  defp ensure_text_component(%__MODULE__{current: %{buf: buf, md: md}} = t) do
    {t, buf, md}
  end

  defp ensure_text_component(%__MODULE__{} = t) do
    md = Markdown.new(t.tui)

    panel =
      MessagePanel.new(t.tui,
        child: md,
        rail_color: Theme.accent_color(),
        gap_style: Theme.panel_alt_style()
      )

    Box.add_child(t.container, panel)
    {%{t | current: %{buf: "", md: md}}, "", md}
  end

  defp welcome_text do
    [
      "Hi, I am **Baymax**, your personal agent.",
      "",
      "Ask me anything; I can read/write files and run shell commands.",
      "",
      "`Ctrl+P` command palette  ·  `Ctrl+C` exit"
    ]
    |> Enum.join("\n")
  end

  defp help_text do
    [
      "**Baymax help**",
      "",
      "- `Enter` sends; `Ctrl+J` inserts a newline",
      "- `Ctrl+P` opens the command palette",
      "- `/clear` resets the conversation",
      "- `Esc` stops the agent while it is working",
      "- `/quit` exits",
      "- Mouse wheel / `PageUp` / `PageDown` scroll; `Ctrl+Home` / `Ctrl+End` jump",
      "- `Ctrl+C` exits"
    ]
    |> Enum.join("\n")
  end
end
