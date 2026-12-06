defmodule AgentTui.TuiAltScreen do
  alias AgentTui.{
    Component,
    Keybindings,
    Layout,
    Ref,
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

  def new(terminal, opts \\ []) do
    tui = %{Tui.new(terminal, opts) | module: __MODULE__}
    Tui.add_input_listener(tui, &alt_screen_listener(tui, &1))
    tui
  end

  def set_layout_tree(tui, tree) do
    Ref.update(tui.ref, fn s ->
      %{s | layout_tree: tree, previous_screen: []}
    end)

    Tui.request_render(tui)
  end

  def set_default_style(tui, style) do
    Ref.update(tui.ref, fn s ->
      %{s | default_style: style, previous_screen: []}
    end)

    Tui.request_render(tui)
  end

  def set_scroll_keys_enabled(tui, enabled) do
    Ref.update(tui.ref, fn s -> %{s | scroll_keys_enabled: enabled} end)
  end

  def get_primary_scroll_view(tui), do: Component.state(tui).primary_scroll_view

  defp scroll_target(tui), do: Component.state(tui).primary_scroll_view

  def scroll_by(tui, lines) do
    case scroll_target(tui) do
      nil ->
        :ok

      sv ->
        before = ScrollView.scroll_top(sv)
        ScrollView.scroll_by(sv, lines)
        if ScrollView.scroll_top(sv) != before, do: Tui.request_render(tui)
        :ok
    end
  end

  def scroll_to_top(tui) do
    case scroll_target(tui) do
      nil ->
        :ok

      sv ->
        before = ScrollView.scroll_top(sv)
        ScrollView.scroll_to_start(sv)
        if ScrollView.scroll_top(sv) != before, do: Tui.request_render(tui)
        :ok
    end
  end

  def scroll_to_bottom(tui) do
    case scroll_target(tui) do
      nil ->
        :ok

      sv ->
        before = ScrollView.scroll_top(sv)
        ScrollView.scroll_to_end(sv)
        if ScrollView.scroll_top(sv) != before, do: Tui.request_render(tui)
        :ok
    end
  end

  def before_terminal_start(tui) do
    Ref.update(tui.ref, fn s ->
      %{
        s
        | alt_screen_active: true,
          previous_screen: [],
          previous_width: 0,
          previous_height: 0
      }
    end)

    s = Component.state(tui)

    Terminal.write(
      s.terminal,
      @enter_alt_screen <>
        @disable_autowrap <>
        @enable_mouse_tracking <>
        "\e[2J\e[H\e[?25l"
    )

    :ok
  end

  def before_terminal_stop(_tui), do: :ok

  def after_terminal_start(_tui), do: :ok

  def after_terminal_stop(tui) do
    s = Component.state(tui)

    if s.alt_screen_active do
      Ref.update(tui.ref, fn st -> %{st | alt_screen_active: false} end)

      Terminal.write(
        s.terminal,
        @begin_synchronized_output <>
          @exit_alt_screen <>
          @disable_mouse_tracking <>
          @enable_autowrap <>
          "\e[?25h" <>
          @end_synchronized_output
      )
    end

    :ok
  end

  def render(tui, width), do: Component.container_render(tui, width)

  def invalidate(tui), do: Component.invalidate_children(tui)

  def do_render(tui) do
    s = Component.state(tui)

    if not s.stopped and s.alt_screen_active do
      Ref.update(tui.ref, fn st ->
        %{st | render_requested: false, last_render_ns: System.monotonic_time()}
      end)

      s = Component.state(tui)

      case s.layout_tree do
        nil ->
          :ok

        tree ->
          width = max(1, Terminal.columns(s.terminal))
          height = max(1, Terminal.rows(s.terminal))

          frame = Layout.render_layout_frame(tree, width, height)

          Ref.update(tui.ref, fn st ->
            %{st | primary_scroll_view: frame.f_primary_scroll_view}
          end)

          screen =
            Tui.resolve_fake_cursors(frame.f_lines, s.show_hardware_cursor)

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

          buf = [@begin_synchronized_output]

          buf =
            if full_redraw do
              Ref.update(tui.ref, fn st ->
                %{st | full_redraw_count: st.full_redraw_count + 1}
              end)

              ["\e[2J" | buf]
            else
              buf
            end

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

          Ref.update(tui.ref, fn st ->
            %{
              st
              | previous_screen: screen,
                previous_width: width,
                previous_height: height
            }
          end)

          :ok
      end
    end

    :ok
  end

  defp alt_screen_listener(tui, data) do
    s = Component.state(tui)

    case parse_mouse(data) do
      {64, true} ->
        if s.scroll_keys_enabled, do: scroll_by(tui, -@mouse_wheel_lines)
        :consume

      {65, true} ->
        if s.scroll_keys_enabled, do: scroll_by(tui, @mouse_wheel_lines)
        :consume

      {_button, _press} ->
        :consume

      nil ->
        if not s.scroll_keys_enabled do
          :continue
        else
          handled =
            cond do
              Keybindings.matches(data, "tui.altScreen.pageUp") ->
                scroll_by(tui, -page_amount(tui))
                true

              Keybindings.matches(data, "tui.altScreen.pageDown") ->
                scroll_by(tui, page_amount(tui))
                true

              Keybindings.matches(data, "tui.altScreen.top") ->
                scroll_to_top(tui)
                true

              Keybindings.matches(data, "tui.altScreen.bottom") ->
                scroll_to_bottom(tui)
                true

              true ->
                false
            end

          if handled, do: :consume, else: :continue
        end
    end
  end

  defp page_amount(tui) do
    case scroll_target(tui) do
      nil -> 1
      sv -> max(1, ScrollView.viewport_height(sv) - @page_scroll_overlap)
    end
  end
end
