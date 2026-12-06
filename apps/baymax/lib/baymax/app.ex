defmodule Baymax.App do
  @moduledoc false

  alias AgentCore.{Agent, BuiltinTools, Message}
  alias AgentCore.Message.AssistantMessage

  alias AgentTui.{
    Box,
    Component,
    Composer,
    Editor,
    Env,
    Input,
    Keys,
    Layout,
    Loader,
    ScrollView,
    SelectList,
    Sidebar,
    Terminal,
    Theme,
    Tui,
    TuiAltScreen,
    Utils
  }

  alias AgentTui.Editor.EditorTheme
  alias AgentTui.Loader.Indicator
  alias AgentTui.SelectList.{SelectItem, SelectListTheme}
  alias AgentTui.Sidebar.SidebarData
  alias Baymax.{Config, Fmt, PaletteView, Transcript, WebSearch}

  defmodule Flags do
    @moduledoc false

    defstruct session_start: 0.0,
              session_title: "New session",
              is_responding: false,
              show_thought_record: false,
              palette_open: false

    def init(opts \\ []), do: struct(__MODULE__, opts)
  end

  defmodule State do
    @moduledoc false

    defstruct [
      :agent,
      :tui,
      :transcript,
      :loader,
      :editor,
      :flags,
      :palette,
      :turn_start,
      muted: false
    ]
  end

  @version "0.1.0"

  def version, do: @version

  def escape_stops_agent(responding, palette_open, data) do
    responding and not palette_open and Keys.matches_key(data, "escape")
  end

  def run do
    {model, stream_fn} = Config.make_provider()

    {:ok, agent} =
      Agent.start_link(
        system_prompt:
          "You are Baymax, the user's smart personal agent running in a terminal. You help " <>
            "with questions, planning, files, and shell tasks using your tools. Keep answers " <>
            "concise and use markdown. When asked who you are, say you are Baymax.",
        model: model,
        stream_fn: stream_fn,
        tools: build_tools()
      )

    app = self()

    {:ok, terminal} = Terminal.start_link()
    {:ok, tui} = TuiAltScreen.start_link(terminal)

    flags = Tui.register(tui, Flags, session_start: Message.now())

    left_bg = fn line ->
      Theme.paint_line(Theme.panel_alt_style(), Utils.visible_width(line), line)
    end

    scroll_state = ScrollView.new(tui)
    transcript = Transcript.new(tui, scroll_state, left_bg)
    transcript_box = Transcript.container(transcript)

    loader = Loader.new(tui, &Fmt.accent/1, &Fmt.dim/1, message: "Thinking...")

    loader_box = Box.new(tui, padding_x: 1, padding_y: 0, bg_fn: left_bg)
    Box.add_child(loader_box, loader)

    editor =
      Editor.new(tui, %EditorTheme{border_color: &Fmt.accent/1},
        show_borders: false,
        placeholder: "Type a message..."
      )

    composer =
      Composer.new(tui,
        child: editor,
        padding_x: 2,
        padding_right: 2,
        padding_y: 1,
        footer_gap: 1,
        footer_left: fn _env ->
          Fmt.accent("BUILD") <> Fmt.dim(" · enter send")
        end,
        footer_right: fn _env -> Fmt.dim(model.model_id) end
      )

    workspace = Fmt.abbreviate_home(File.cwd!())
    tool_names = Enum.map(Agent.tools(agent), & &1.name)

    sidebar =
      Sidebar.new(
        tui,
        fn env ->
          f = Env.component_state(env, flags)
          {tokens, cost} = usage_stats(agent)

          %SidebarData{
            title: f.session_title,
            context_tokens: tokens,
            context_window: model.context_window,
            cost_usd: cost,
            tools: tool_names,
            session: Fmt.format_duration(Message.now() - f.session_start),
            workspace: workspace,
            version: @version
          }
        end
      )

    palette_filter = Input.new(tui)

    palette_list =
      SelectList.new(
        tui,
        [
          %SelectItem{
            value: "/help",
            label: "/help",
            description: "show keyboard and command help"
          },
          %SelectItem{
            value: "/clear",
            label: "/clear",
            description: "clear the conversation"
          },
          %SelectItem{
            value: "/quit",
            label: "/quit",
            description: "quit baymax"
          }
        ],
        5,
        %SelectListTheme{
          selected_prefix: &Fmt.accent/1,
          selected_text: &Fmt.accent/1,
          description: &Fmt.dim/1,
          scroll_info: &Fmt.dim/1,
          no_match: &Fmt.dim/1
        }
      )

    palette = PaletteView.new(tui, palette_filter, palette_list)

    palette_box = Box.new(tui, padding_x: 0, padding_y: 0, bg_fn: left_bg)
    Box.add_child(palette_box, palette)

    TuiAltScreen.set_default_style(tui, Theme.default_style())

    TuiAltScreen.set_layout_tree(
      tui,
      {:hstack, 1,
       [
         {{:vstack, 0,
           [
             {{:scroll, {:leaf, transcript_box}, scroll_state},
              Layout.opts(grow: 1, basis: 1)},
             {{:leaf, loader_box},
              Layout.opts(
                visible: fn env ->
                  f = Env.component_state(env, flags)
                  f.is_responding or f.show_thought_record
                end
              )},
             {{:leaf, palette_box},
              Layout.opts(
                visible: fn env ->
                  Env.component_state(env, flags).palette_open
                end
              )},
             {{:leaf, composer}, Layout.default_opts()}
           ]}, Layout.opts(grow: 1, basis: 1, bg: Theme.panel_alt_style())},
         {{:leaf, sidebar}, Layout.opts(basis: 42, shrink: 0)}
       ]}
    )

    Editor.set_on_submit(editor, fn value -> send(app, {:submit, value}) end)

    SelectList.set_on_select(palette_list, fn item ->
      send(app, {:command, item.value})
    end)

    SelectList.set_on_cancel(palette_list, fn -> send(app, :palette_cancel) end)

    _unsubscribe_events = Agent.subscribe(agent, app)

    _remover_keys =
      Tui.add_input_listener(tui, fn data ->
        cond do
          Keys.matches_key(data, "ctrl+p") ->
            send(app, :toggle_palette)
            :consume

          Keys.matches_key(data, "ctrl+c") ->
            send(app, :quit)
            :consume

          Keys.matches_key(data, "escape") ->
            send(app, :escape_pressed)
            :continue

          true ->
            :continue
        end
      end)

    case System.get_env("BAYMAX_INPUT_LOG") do
      nil ->
        :ok

      path ->
        _input_log_listener =
          Tui.add_input_listener(tui, fn data ->
            File.write!(path, inspect(data) <> "\n", [:append])
            :continue
          end)

        :ok
    end

    Tui.set_focus(tui, editor)
    Tui.start(tui)

    state = %State{
      agent: agent,
      tui: tui,
      transcript: transcript,
      loader: loader,
      editor: editor,
      flags: flags,
      palette: palette,
      turn_start: 0.0,
      muted: false
    }

    schedule_tick()
    run_loop(state)
  end

  defp run_loop(state) do
    receive do
      :quit ->
        Tui.stop(state.tui)

      message ->
        run_loop(handle_message(state, message))
    end
  end

  defp handle_message(state, {:submit, value}), do: handle_submit(state, value)

  defp handle_message(state, {:command, value}),
    do: handle_command(state, value)

  defp handle_message(state, :toggle_palette), do: toggle_palette(state)

  defp handle_message(state, :palette_cancel), do: close_palette(state)

  defp handle_message(state, :escape_pressed), do: handle_escape(state)

  defp handle_message(state, {:agent_event, event}),
    do: handle_agent_event(state, event)

  defp handle_message(state, :tick) do
    Tui.request_render(state.tui)
    schedule_tick()
    state
  end

  defp handle_message(state, _message), do: state

  defp handle_submit(state, value) do
    if Component.state(state.flags).is_responding do
      state
    else
      trimmed = String.trim(value)

      cond do
        trimmed == "/clear" ->
          clear_conversation(state)

        trimmed == "/help" ->
          show_help(state)

        trimmed == "/quit" ->
          send(self(), :quit)
          state

        trimmed == "" ->
          state

        true ->
          start_turn(state, trimmed)
      end
    end
  end

  defp handle_command(state, value) do
    state = close_palette(state)

    case value do
      "/help" ->
        show_help(state)

      "/clear" ->
        clear_conversation(state)

      "/quit" ->
        send(self(), :quit)
        state

      _ ->
        state
    end
  end

  defp show_help(state) do
    %{state | transcript: Transcript.show_help(state.transcript)}
  end

  defp start_turn(state, prompt) do
    set_session_title(state.flags, prompt)

    Component.update(state.flags, fn f ->
      %{f | is_responding: true, show_thought_record: false}
    end)

    transcript =
      state.transcript
      |> Transcript.reset_streaming()
      |> Transcript.add_user_message(prompt)

    Loader.set_message(state.loader, "Thinking...")
    Loader.set_indicator(state.loader, nil)
    Editor.set_disable_submit(state.editor, true)
    Agent.prompt(state.agent, prompt)
    Tui.request_render(state.tui)

    %{state | transcript: transcript, turn_start: Message.now()}
  end

  defp finish_turn(state, aborted) do
    Loader.stop(state.loader)
    Loader.set_indicator(state.loader, %Indicator{frames: [], interval_ms: 0})

    Loader.set_message(
      state.loader,
      Fmt.yellow("✻") <>
        Fmt.dim(
          " Thought (" <>
            Fmt.format_short_duration(Message.now() - state.turn_start) <>
            ")"
        ) <>
        if(aborted, do: Fmt.red(" · aborted"), else: "")
    )

    Component.update(state.flags, fn f ->
      %{f | show_thought_record: true, is_responding: false}
    end)

    transcript = Transcript.reset_streaming(state.transcript)
    Editor.set_disable_submit(state.editor, false)
    Tui.request_render(state.tui)
    %{state | transcript: transcript}
  end

  defp clear_conversation(state) do
    transcript = Transcript.reset(state.transcript)
    Agent.reset(state.agent)

    Component.update(state.flags, fn f ->
      %{
        f
        | session_title: "New session",
          session_start: Message.now(),
          show_thought_record: false
      }
    end)

    %{state | transcript: transcript}
  end

  defp handle_escape(state) do
    f = Component.state(state.flags)

    if escape_stops_agent(f.is_responding, f.palette_open, "\e") do
      Agent.abort(state.agent)
      transcript = Transcript.add_aborted(state.transcript)
      state = finish_turn(state, true)
      %{state | transcript: transcript, muted: true}
    else
      state
    end
  end

  defp handle_agent_event(state, :agent_start), do: %{state | muted: false}

  defp handle_agent_event(state, {:agent_end, _result}) do
    if Component.state(state.flags).is_responding do
      finish_turn(state, false)
    else
      state
    end
  end

  defp handle_agent_event(state, event) do
    if state.muted do
      state
    else
      %{state | transcript: Transcript.handle_event(state.transcript, event)}
    end
  end

  defp toggle_palette(state) do
    if Component.state(state.flags).palette_open do
      close_palette(state)
    else
      open_palette(state, "")
    end
  end

  defp open_palette(state, filter) do
    Component.update(state.flags, &%{&1 | palette_open: true})
    TuiAltScreen.set_scroll_keys_enabled(state.tui, false)
    Input.set_value(PaletteView.filter(state.palette), filter)
    SelectList.set_filter(PaletteView.list(state.palette), filter)
    Tui.set_focus(state.tui, state.palette)
    Tui.request_render(state.tui)
    state
  end

  defp close_palette(state) do
    Component.update(state.flags, &%{&1 | palette_open: false})
    TuiAltScreen.set_scroll_keys_enabled(state.tui, true)
    Tui.set_focus(state.tui, state.editor)
    Tui.request_render(state.tui)
    state
  end

  defp set_session_title(flags, prompt) do
    if Component.state(flags).session_title == "New session" do
      first_line =
        prompt
        |> String.split("\n")
        |> List.first("")
        |> String.trim()

      if first_line != "" do
        Component.update(flags, fn f ->
          %{
            f
            | session_title:
                Utils.truncate_to_width(first_line, 80, ellipsis: "…")
          }
        end)
      end
    end
  end

  defp usage_stats(agent) do
    Agent.messages(agent)
    |> Enum.reduce({0, 0.0}, fn
      %AssistantMessage{usage: usage}, {tokens, cost} ->
        tokens =
          if usage.total_tokens > 0, do: usage.total_tokens, else: tokens

        {tokens, cost + usage.cost_usd}

      _message, acc ->
        acc
    end)
  end

  defp build_tools do
    tools = BuiltinTools.create()

    case Config.get_config(["TAVILY_API_KEY"]) do
      api_key when is_binary(api_key) and api_key != "" ->
        tools ++ [WebSearch.create(api_key)]

      _ ->
        tools
    end
  end

  defp schedule_tick, do: Process.send_after(self(), :tick, 1000)
end
