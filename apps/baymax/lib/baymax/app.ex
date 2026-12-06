defmodule Baymax.App do
  alias AgentCore.{Agent, BuiltinTools, Types}
  alias AgentCore.Types.AssistantMessage

  alias AgentTui.{
    Box,
    Composer,
    Editor,
    Input,
    Keys,
    Layout,
    Loader,
    Ref,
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

  @version "0.1.0"

  def version, do: @version

  def escape_stops_agent(responding, palette_open, data) do
    responding and not palette_open and Keys.matches_key(data, "escape")
  end

  def run do
    {model, stream_fn} = Config.make_provider()

    agent =
      Agent.create(
        system_prompt:
          "You are Baymax, the user's smart personal agent running in a terminal. You help " <>
            "with questions, planning, files, and shell tasks using your tools. Keep answers " <>
            "concise and use markdown. When asked who you are, say you are Baymax.",
        model: model,
        stream_fn: stream_fn,
        tools: build_tools()
      )

    parent = self()
    quit = fn -> send(parent, :quit) end

    session_start = Ref.new(Types.now())
    session_title = Ref.new("New session")
    is_responding = Ref.new(false)
    show_thought_record = Ref.new(false)
    turn_start = Ref.new(0.0)
    palette_open = Ref.new(false)
    turn_id = Ref.new(0)
    abort_muted = Ref.new(false)
    workspace = Fmt.abbreviate_home(File.cwd!())
    tool_names = Enum.map(Agent.get_tools(agent), & &1.name)

    get_stats = fn ->
      {tokens, cost} =
        Enum.reduce(Agent.get_messages(agent), {0, 0.0}, fn
          %AssistantMessage{} = message, {tokens, cost} ->
            tokens =
              if message.usage.total_tokens > 0,
                do: message.usage.total_tokens,
                else: tokens

            {tokens, cost + message.usage.cost_usd}

          _message, acc ->
            acc
        end)

      %{
        tokens: tokens,
        cost_usd: cost,
        elapsed: Types.now() - Ref.get(session_start),
        working: Ref.get(is_responding)
      }
    end

    left_bg = fn line ->
      Theme.paint_line(Theme.panel_alt_style(), Utils.visible_width(line), line)
    end

    terminal = Terminal.new()
    tui = TuiAltScreen.new(terminal)

    scroll_state = ScrollView.new()
    transcript = Transcript.new(tui, scroll_state)

    transcript_box = Box.new(padding_x: 2, padding_y: 1, bg_fn: left_bg)
    Box.add_child(transcript_box, Transcript.container(transcript))

    loader = Loader.new(tui, &Fmt.accent/1, &Fmt.dim/1, message: "Thinking...")

    loader_box = Box.new(padding_x: 1, padding_y: 0, bg_fn: left_bg)
    Box.add_child(loader_box, loader)

    editor =
      Editor.new(tui, %EditorTheme{et_border_color: &Fmt.accent/1},
        show_borders: false,
        placeholder: "Type a message..."
      )

    composer =
      Composer.new(
        child: editor,
        padding_x: 2,
        padding_right: 2,
        padding_y: 1,
        footer_gap: 1,
        footer_left: fn -> Fmt.accent("BUILD") <> Fmt.dim(" · enter send") end,
        footer_right: fn -> Fmt.dim(model.model_id) end
      )

    sidebar =
      Sidebar.new(fn ->
        stats = get_stats.()

        %SidebarData{
          sd_title: Ref.get(session_title),
          sd_context_tokens: stats.tokens,
          sd_context_window: model.context_window,
          sd_cost_usd: stats.cost_usd,
          sd_tools: tool_names,
          sd_session: Fmt.format_duration(stats.elapsed),
          sd_workspace: workspace,
          sd_version: @version
        }
      end)

    palette_filter = Input.new()

    palette_list =
      SelectList.new(
        [
          %SelectItem{
            si_value: "/help",
            si_label: "/help",
            si_description: "show keyboard and command help"
          },
          %SelectItem{
            si_value: "/clear",
            si_label: "/clear",
            si_description: "clear the conversation"
          },
          %SelectItem{
            si_value: "/quit",
            si_label: "/quit",
            si_description: "quit baymax"
          }
        ],
        5,
        %SelectListTheme{
          sl_selected_prefix: &Fmt.accent/1,
          sl_selected_text: &Fmt.accent/1,
          sl_description: &Fmt.dim/1,
          sl_scroll_info: &Fmt.dim/1,
          sl_no_match: &Fmt.dim/1
        }
      )

    palette = PaletteView.new(palette_filter, palette_list)

    palette_box = Box.new(padding_x: 0, padding_y: 0, bg_fn: left_bg)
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
                visible: fn ->
                  Ref.get(is_responding) || Ref.get(show_thought_record)
                end
              )},
             {{:leaf, palette_box},
              Layout.opts(visible: fn -> Ref.get(palette_open) end)},
             {{:leaf, composer}, Layout.default_opts()}
           ]}, Layout.opts(grow: 1, basis: 1, bg: Theme.panel_alt_style())},
         {{:leaf, sidebar}, Layout.opts(basis: 42, shrink: 0)}
       ]}
    )

    _unsubscribe_events =
      Agent.subscribe(agent, fn event ->
        case event do
          :agent_start -> Ref.put(abort_muted, false)
          _ -> :ok
        end

        unless Ref.get(abort_muted),
          do: Transcript.handle_event(transcript, event)
      end)

    clear_conversation = fn ->
      Transcript.reset(transcript)
      Agent.reset(agent)
      Ref.put(session_title, "New session")
      Ref.put(session_start, Types.now())
      Ref.put(show_thought_record, false)
    end

    set_session_title = fn prompt ->
      if Ref.get(session_title) == "New session" do
        first_line =
          prompt
          |> String.split("\n")
          |> List.first("")
          |> String.trim()

        if first_line != "" do
          Ref.put(
            session_title,
            Utils.truncate_to_width(first_line, 80, ellipsis: "…")
          )
        end
      end
    end

    finish_turn_ui = fn aborted ->
      Loader.stop(loader)
      Loader.set_indicator(loader, %Indicator{li_frames: [], li_interval_ms: 0})

      Loader.set_message(
        loader,
        Fmt.yellow("✻") <>
          Fmt.dim(
            " Thought (" <>
              Fmt.format_short_duration(Types.now() - Ref.get(turn_start)) <>
              ")"
          ) <>
          if(aborted, do: Fmt.red(" · aborted"), else: "")
      )

      Ref.put(show_thought_record, true)
      Transcript.reset_streaming(transcript)
      Ref.put(is_responding, false)
      Editor.set_disable_submit(editor, false)
      Tui.request_render(tui)
    end

    editor_submit = fn value ->
      unless Ref.get(is_responding) do
        trimmed = String.trim(value)

        cond do
          trimmed == "/clear" ->
            clear_conversation.()

          trimmed == "/help" ->
            Transcript.show_help(transcript)

          trimmed == "/quit" ->
            quit.()

          trimmed == "" ->
            :ok

          true ->
            Ref.put(is_responding, true)
            Ref.put(show_thought_record, false)
            Editor.set_disable_submit(editor, true)
            set_session_title.(trimmed)
            Transcript.reset_streaming(transcript)
            Transcript.add_user_message(transcript, trimmed)
            Loader.set_message(loader, "Thinking...")
            Loader.set_indicator(loader, nil)
            Ref.put(turn_start, Types.now())
            Tui.request_render(tui)
            Ref.update(turn_id, &(&1 + 1))
            my_turn = Ref.get(turn_id)

            Tui.fork_fiber(tui, fn ->
              try do
                wait_until_not_streaming(agent)
                Agent.prompt(agent, trimmed)
              rescue
                exception ->
                  Transcript.add_error(
                    transcript,
                    Fmt.red("⚠ " <> Exception.message(exception))
                  )
              end

              if Ref.get(turn_id) == my_turn, do: finish_turn_ui.(false)
            end)

            :ok
        end
      end
    end

    Editor.set_on_submit(editor, editor_submit)

    open_palette = fn filter ->
      Ref.put(palette_open, true)
      TuiAltScreen.set_scroll_keys_enabled(tui, false)
      Input.set_value(palette_filter, filter)
      SelectList.set_filter(palette_list, filter)
      Tui.set_focus(tui, palette)
      Tui.request_render(tui)
    end

    close_palette = fn ->
      Ref.put(palette_open, false)
      TuiAltScreen.set_scroll_keys_enabled(tui, true)
      Tui.set_focus(tui, editor)
      Tui.request_render(tui)
    end

    SelectList.set_on_select(
      palette_list,
      fn item ->
        close_palette.()

        case item.si_value do
          "/help" -> Transcript.show_help(transcript)
          "/clear" -> clear_conversation.()
          "/quit" -> quit.()
          _ -> :ok
        end
      end
    )

    SelectList.set_on_cancel(palette_list, close_palette)

    _unsubscribe_keys =
      Tui.add_input_listener(tui, fn data ->
        cond do
          Keys.matches_key(data, "ctrl+p") ->
            if Ref.get(palette_open),
              do: close_palette.(),
              else: open_palette.("")

            :consume

          Keys.matches_key(data, "ctrl+c") ->
            quit.()
            :consume

          escape_stops_agent(
            Ref.get(is_responding),
            Ref.get(palette_open),
            data
          ) ->
            Agent.abort(agent)
            Ref.put(abort_muted, true)
            Ref.update(turn_id, &(&1 + 1))
            Transcript.add_aborted(transcript)
            finish_turn_ui.(true)
            :consume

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

    Tui.fork_fiber(tui, fn -> ticker_loop(tui) end)

    receive do
      :quit -> :ok
    end

    Tui.stop(tui)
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

  defp wait_until_not_streaming(agent) do
    if Agent.get_is_streaming(agent) do
      Process.sleep(10)
      wait_until_not_streaming(agent)
    end
  end

  defp ticker_loop(tui) do
    Process.sleep(1000)
    Tui.request_render(tui)
    ticker_loop(tui)
  end
end
