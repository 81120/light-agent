defmodule AgentTui.TuiAltScreen do
  @moduledoc false

  alias AgentTui.{
    Component,
    Env,
    Keybindings,
    Layout,
    ScrollView,
    Terminal,
    Theme,
    Tui,
    Utils
  }

  @enter_alt_screen "\e[?1049h"
  @exit_alt_screen "\e[?1049l"
  @disable_autowrap "\e[?7l"
  @enable_autowrap "\e[?7h"
  @begin_synchronized_output "\e[?2026h"
  @end_synchronized_output "\e[?2026l"
  @page_scroll_overlap 4
  @enable_mouse_tracking "\e[?1000h\e[?1006h"
  @disable_mouse_tracking "\e[?1006l\e[?1000l"
  @mouse_wheel_lines 3

  def page_scroll_overlap, do: @page_scroll_overlap
  def mouse_wheel_lines, do: @mouse_wheel_lines

  def parse_sgr_mouse(data) do
    if String.starts_with?(data, "\e[<") and
         (String.ends_with?(data, "M") or String.ends_with?(data, "m")) and
         byte_size(data) >= 6 do
      body = binary_part(data, 3, byte_size(data) - 4)
      press = String.ends_with?(data, "M")

      case String.split(body, ";") do
        [cb | _] ->
          case Integer.parse(cb) do
            {b, ""} -> {b, press}
            _ -> nil
          end

        [] ->
          nil
      end
    else
      nil
    end
  end

  def parse_legacy_mouse(data) do
    if String.starts_with?(data, "\e[M") and byte_size(data) >= 6 do
      button = :binary.at(data, 3) - 32
      if button >= 0, do: {button, true}, else: nil
    else
      nil
    end
  end

  def parse_mouse(data) do
    case parse_sgr_mouse(data) do
      nil -> parse_legacy_mouse(data)
      report -> report
    end
  end

  def start_link(terminal, opts \\ []) do
    Tui.start_link(terminal, Keyword.put(opts, :module, __MODULE__))
  end

  def set_layout_tree(tui, tree),
    do: GenServer.call(tui, {:module_call, {:set_layout_tree, tree}})

  def set_default_style(tui, style),
    do: GenServer.call(tui, {:module_call, {:set_default_style, style}})

  def set_scroll_keys_enabled(tui, enabled),
    do: GenServer.call(tui, {:module_call, {:set_scroll_keys_enabled, enabled}})

  def get_primary_scroll_view(tui),
    do: GenServer.call(tui, {:module_call, :get_primary_scroll_view})

  def scroll_by(tui, lines),
    do: GenServer.call(tui, {:module_call, {:scroll_by, lines}})

  def scroll_to_top(tui),
    do: GenServer.call(tui, {:module_call, :scroll_to_top})

  def scroll_to_bottom(tui),
    do: GenServer.call(tui, {:module_call, :scroll_to_bottom})

  def handle_msg({:set_layout_tree, tree}, s) do
    {:reply, :ok, request_render(%{s | layout_tree: tree, previous_screen: []})}
  end

  def handle_msg({:set_default_style, style}, s) do
    {:reply, :ok,
     request_render(%{s | default_style: style, previous_screen: []})}
  end

  def handle_msg({:set_scroll_keys_enabled, enabled}, s) do
    {:reply, :ok, %{s | scroll_keys_enabled: enabled}}
  end

  def handle_msg(:get_primary_scroll_view, s) do
    {:reply, s.primary_scroll_view, s}
  end

  def handle_msg({:scroll_by, lines}, s) do
    {changed, s} =
      scroll_primary(s, &elem(ScrollView.scroll_by_state(&1, lines), 0))

    {:reply, :ok, if(changed, do: request_render(s), else: s)}
  end

  def handle_msg(:scroll_to_top, s) do
    {changed, s} = scroll_primary(s, &ScrollView.scroll_to_start_state/1)
    {:reply, :ok, if(changed, do: request_render(s), else: s)}
  end

  def handle_msg(:scroll_to_bottom, s) do
    {changed, s} = scroll_primary(s, &ScrollView.scroll_to_end_state/1)
    {:reply, :ok, if(changed, do: request_render(s), else: s)}
  end

  def before_terminal_start(s) do
    Terminal.write(
      s.terminal,
      @enter_alt_screen <>
        @disable_autowrap <>
        @enable_mouse_tracking <>
        "\e[2J\e[H\e[?25l"
    )

    %{
      s
      | alt_screen_active: true,
        previous_screen: [],
        previous_width: 0,
        previous_height: 0
    }
  end

  def before_terminal_stop(s), do: s

  def after_terminal_start(s), do: s

  def after_terminal_stop(s) do
    if s.alt_screen_active do
      Terminal.write(
        s.terminal,
        @begin_synchronized_output <>
          @exit_alt_screen <>
          @disable_mouse_tracking <>
          @enable_autowrap <>
          "\e[?25h" <>
          @end_synchronized_output
      )

      %{s | alt_screen_active: false}
    else
      s
    end
  end

  def handle_input(s, data) do
    case parse_mouse(data) do
      {64, true} ->
        {true, scroll_if_enabled(s, -@mouse_wheel_lines)}

      {65, true} ->
        {true, scroll_if_enabled(s, @mouse_wheel_lines)}

      {_button, _press} ->
        {true, s}

      nil ->
        if not s.scroll_keys_enabled do
          {false, s}
        else
          case scroll_key(s, data) do
            nil -> {false, s}
            {fun, s} -> {true, fun.(s)}
          end
        end
    end
  end

  def do_render(s) do
    if s.stopped or not s.alt_screen_active do
      s
    else
      Env.clear_updates()

      s
      |> do_render_frame()
      |> Tui.flush_render_updates()
    end
  end

  defp do_render_frame(s) do
    s = %{s | last_render_ns: System.monotonic_time()}

    case s.layout_tree do
      nil ->
        s

      tree ->
        width = max(1, Terminal.columns(s.terminal))
        height = max(1, Terminal.rows(s.terminal))

        frame = Layout.render_layout_frame(tree, width, height, Tui.make_env(s))

        s = %{s | primary_scroll_view: frame.primary_scroll_view}

        screen =
          Tui.resolve_fake_cursors(frame.lines, s.show_hardware_cursor)

        {cursor_pos, screen} = Tui.extract_cursor_position(screen, height)
        screen = Tui.apply_line_resets(screen)

        screen =
          Enum.map(screen, fn line ->
            if Utils.visible_width(line) <= width,
              do: line,
              else: Utils.slice_by_column(line, 0, width, true)
          end)

        screen =
          case s.default_style do
            nil -> screen
            style -> Enum.map(screen, &Theme.paint_line(style, width, &1))
          end

        full_redraw =
          s.previous_screen == [] or s.previous_width != width or
            s.previous_height != height

        s =
          if full_redraw,
            do: %{s | full_redraw_count: s.full_redraw_count + 1},
            else: s

        buf = [@begin_synchronized_output]

        buf = if full_redraw, do: ["\e[2J" | buf], else: buf

        screen_tuple = List.to_tuple(screen)
        prev_tuple = List.to_tuple(s.previous_screen)

        buf =
          0..(height - 1)//1
          |> Enum.reduce(buf, fn row, buf ->
            line = elem(screen_tuple, row)

            old_line =
              if row < tuple_size(prev_tuple),
                do: elem(prev_tuple, row),
                else: ""

            if full_redraw or line != old_line do
              [["\e[#{row + 1};1H\e[2K", line] | buf]
            else
              buf
            end
          end)

        buf =
          case cursor_pos do
            {cursor_row, cursor_col} ->
              visibility =
                if s.show_hardware_cursor, do: "\e[?25h", else: "\e[?25l"

              [
                [
                  "\e[#{cursor_row + 1};#{min(width, cursor_col) + 1}H",
                  visibility
                ]
                | buf
              ]

            nil ->
              ["\e[?25l" | buf]
          end

        data =
          [@end_synchronized_output | buf]
          |> Enum.reverse()
          |> IO.iodata_to_binary()

        Terminal.write(s.terminal, data)

        %{
          s
          | previous_screen: screen,
            previous_width: width,
            previous_height: height
        }
    end
  end

  defp request_render(s) do
    send(self(), :request_render)
    s
  end

  defp scroll_if_enabled(s, lines) do
    if s.scroll_keys_enabled do
      {changed, s} =
        scroll_primary(s, &elem(ScrollView.scroll_by_state(&1, lines), 0))

      if changed, do: request_render(s), else: s
    else
      s
    end
  end

  defp scroll_key(s, data) do
    cond do
      Keybindings.matches(data, "tui.altScreen.pageUp") ->
        {scroll_fun(-page_amount(s)), s}

      Keybindings.matches(data, "tui.altScreen.pageDown") ->
        {scroll_fun(page_amount(s)), s}

      Keybindings.matches(data, "tui.altScreen.top") ->
        {&scroll_top_fun(&1, :top), s}

      Keybindings.matches(data, "tui.altScreen.bottom") ->
        {&scroll_top_fun(&1, :bottom), s}

      true ->
        nil
    end
  end

  defp scroll_fun(lines) do
    fn s ->
      {changed, s} =
        scroll_primary(s, &elem(ScrollView.scroll_by_state(&1, lines), 0))

      if changed, do: request_render(s), else: s
    end
  end

  defp scroll_top_fun(s, which) do
    fun =
      case which do
        :top -> &ScrollView.scroll_to_start_state/1
        :bottom -> &ScrollView.scroll_to_end_state/1
      end

    {changed, s} = scroll_primary(s, fun)
    if changed, do: request_render(s), else: s
  end

  defp page_amount(s) do
    case primary_scroll_state(s) do
      {_id, _module, sv} -> max(1, sv.viewport_height - @page_scroll_overlap)
      nil -> 1
    end
  end

  defp scroll_primary(s, fun) do
    case primary_scroll_state(s) do
      nil ->
        {false, s}

      {id, module, sv} ->
        next = fun.(sv)
        changed = next.scroll_top != sv.scroll_top

        {
          changed,
          %{s | components: Map.put(s.components, id, {module, next})}
        }
    end
  end

  defp primary_scroll_state(%{primary_scroll_view: %Component{id: id}} = s) do
    case Map.fetch(s.components, id) do
      {:ok, {module, sv}} -> {id, module, sv}
      :error -> nil
    end
  end

  defp primary_scroll_state(_s), do: nil
end
