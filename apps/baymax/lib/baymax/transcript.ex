defmodule Baymax.Transcript do
  @moduledoc false

  alias AgentCore.Types
  alias AgentCore.Types.AssistantMessage

  alias AgentTui.{
    Component,
    Markdown,
    MessagePanel,
    Ref,
    ScrollView,
    Spacer,
    Text,
    Theme,
    Tui
  }

  alias Baymax.Fmt

  defstruct container: nil,
            scroll_state: nil,
            tui: nil,
            current: nil,
            thought_buf: nil,
            thought_line: nil,
            thought_body: nil,
            thought_start: 0.0,
            tool_components: %{}

  def new(tui, scroll_state) do
    t =
      Ref.new(%__MODULE__{
        container: Component.container_new(),
        scroll_state: scroll_state,
        tui: tui
      })

    add_welcome(t)
    t
  end

  def container(t), do: Ref.get(t).container

  def add_markdown(t, text) do
    md = Markdown.new()
    Markdown.set_text(md, text)
    Component.add_child(Ref.get(t).container, md)
  end

  def scroll_to_end(t) do
    s = Ref.get(t)
    ScrollView.scroll_to_end(s.scroll_state)
    Tui.request_render(s.tui)
  end

  def show_help(t) do
    Component.add_child(Ref.get(t).container, Spacer.new(lines: 1))
    add_markdown(t, help_text())
    scroll_to_end(t)
  end

  def reset(t) do
    Component.clear(Ref.get(t).container)
    reset_streaming(t)
    add_welcome(t)
    scroll_to_end(t)
  end

  def add_user_message(t, prompt) do
    line =
      Text.new(
        text_value: Fmt.blue("› ") <> prompt,
        padding_x: 0,
        padding_y: 0
      )

    panel =
      MessagePanel.new(
        child: line,
        rail_color: Theme.blue_color(),
        gap_style: Theme.panel_alt_style()
      )

    Component.add_child(Ref.get(t).container, panel)
    scroll_to_end(t)
  end

  def add_error(t, message) do
    line = Text.new(text_value: message, padding_x: 0, padding_y: 0)

    panel =
      MessagePanel.new(
        child: line,
        rail_color: Theme.red_color(),
        gap_style: Theme.panel_alt_style()
      )

    Component.add_child(Ref.get(t).container, panel)
  end

  def add_aborted(t), do: add_error(t, Fmt.red("⚠ aborted"))

  def reset_streaming(t) do
    Ref.update(t, fn s ->
      %{
        s
        | current: nil,
          thought_buf: nil,
          thought_line: nil,
          thought_body: nil
      }
    end)
  end

  def handle_event(
        t,
        {:message_update, _message, {:text_delta, _index, delta, _partial}}
      ) do
    {buf, md} = ensure_text_component(t)
    buf = buf <> delta
    Ref.update(t, fn s -> %{s | current: %{buf: buf, md: md}} end)
    Markdown.set_text(md, buf)
    Tui.request_render(Ref.get(t).tui)
  end

  def handle_event(
        t,
        {:message_update, _message, {:thinking_start, _index, _partial}}
      ) do
    case Ref.get(t) do
      %__MODULE__{thought_line: nil} ->
        line = Text.new(padding_x: 0, padding_y: 0)
        Text.set_text(line, Fmt.yellow("✻") <> Fmt.dim(" Thinking…"))
        body = Text.new(padding_x: 0, padding_y: 0)

        Ref.update(t, fn s ->
          %{
            s
            | thought_buf: "",
              thought_line: line,
              thought_body: body,
              thought_start: Types.now()
          }
        end)

        s = Ref.get(t)
        Component.add_child(s.container, line)
        Component.add_child(s.container, body)
        Component.add_child(s.container, Spacer.new(lines: 1))
        Tui.request_render(s.tui)

      %__MODULE__{} ->
        :ok
    end
  end

  def handle_event(
        t,
        {:message_update, _message, {:thinking_delta, _index, delta, _partial}}
      ) do
    case Ref.get(t) do
      %__MODULE__{thought_buf: nil} ->
        :ok

      %__MODULE__{thought_body: nil} ->
        :ok

      %__MODULE__{} = s ->
        buf = s.thought_buf <> delta
        Ref.update(t, fn st -> %{st | thought_buf: buf} end)
        Text.set_text(s.thought_body, Fmt.dim(buf))
        Tui.request_render(Ref.get(t).tui)
    end
  end

  def handle_event(
        t,
        {:message_update, _message, {:thinking_end, _index, _content, _partial}}
      ) do
    case Ref.get(t) do
      %__MODULE__{thought_line: nil} ->
        :ok

      %__MODULE__{} = s ->
        duration = Types.now() - s.thought_start

        Text.set_text(
          s.thought_line,
          Fmt.yellow("✻") <>
            Fmt.dim(" Thought (" <> Fmt.format_short_duration(duration) <> ")")
        )

        Ref.update(t, fn st ->
          %{st | thought_buf: nil, thought_line: nil, thought_body: nil}
        end)

        Tui.request_render(Ref.get(t).tui)
    end
  end

  def handle_event(t, {:tool_execution_start, tool_call_id, tool_name, _args}) do
    Ref.update(t, fn s -> %{s | current: nil} end)

    line = Text.new(padding_x: 0, padding_y: 0)
    Text.set_text(line, Fmt.accent("⏺ " <> tool_name) <> Fmt.dim(" running…"))

    Ref.update(t, fn s ->
      %{s | tool_components: Map.put(s.tool_components, tool_call_id, line)}
    end)

    Component.add_child(Ref.get(t).container, line)
    Tui.request_render(Ref.get(t).tui)
  end

  def handle_event(
        t,
        {:tool_execution_end, tool_call_id, tool_name, _result, is_error,
         duration_ms}
      ) do
    case Map.get(Ref.get(t).tool_components, tool_call_id) do
      nil ->
        :ok

      line ->
        ms_text =
          if duration_ms do
            " (#{:erlang.float_to_binary(duration_ms, decimals: 0)}ms)"
          else
            ""
          end

        marker =
          if is_error,
            do: Fmt.red("✗ " <> tool_name),
            else: Fmt.green("✓ " <> tool_name)

        Text.set_text(line, marker <> Fmt.dim(ms_text))

        Ref.update(t, fn s ->
          %{s | tool_components: Map.delete(s.tool_components, tool_call_id)}
        end)

        Tui.request_render(Ref.get(t).tui)
    end
  end

  def handle_event(t, {:message_end, %AssistantMessage{} = message}) do
    case message.stop_reason do
      reason when reason in [:error, :aborted] ->
        label = if message.stop_reason == :aborted, do: "aborted", else: "error"
        text = "⚠ " <> (message.error_message || label)

        case Ref.get(t).current do
          %{md: md} ->
            Markdown.set_text(md, Fmt.red(text))

          nil ->
            add_error(t, Fmt.red(text))
        end

        reset_streaming(t)
        Tui.request_render(Ref.get(t).tui)

      _other ->
        reset_streaming(t)
    end
  end

  def handle_event(_t, _event), do: :ok

  defp add_welcome(t) do
    add_markdown(t, welcome_text())
    Component.add_child(Ref.get(t).container, Spacer.new(lines: 1))
  end

  defp ensure_text_component(t) do
    case Ref.get(t).current do
      %{buf: buf, md: md} ->
        {buf, md}

      nil ->
        md = Markdown.new()

        panel =
          MessagePanel.new(
            child: md,
            rail_color: Theme.accent_color(),
            gap_style: Theme.panel_alt_style()
          )

        Component.add_child(Ref.get(t).container, panel)
        Ref.update(t, fn s -> %{s | current: %{buf: "", md: md}} end)
        {"", md}
    end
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
