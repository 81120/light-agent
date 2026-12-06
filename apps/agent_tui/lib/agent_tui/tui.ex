defmodule AgentTui.Tui do
  @moduledoc false

  alias AgentTui.{Component, Keys, Ref, Terminal, Utils}

  defmodule State do
    defstruct terminal: nil,
              stopped: true,
              fiber_switch: false,
              show_hardware_cursor: false,
              clear_on_shrink: false,
              full_redraw_count: 0,
              render_requested: false,
              last_render_ns: 0,
              focused: nil,
              input_listeners: [],
              on_debug: nil,
              loop_pid: nil,
              render_lock: nil,
              children: [],
              child_lines: nil,
              previous_lines: [],
              previous_width: 0,
              previous_height: 0,
              cursor_row: 0,
              hardware_cursor_row: 0,
              max_lines_rendered: 0,
              previous_viewport_top: 0,
              layout_tree: nil,
              alt_screen_active: false,
              previous_screen: [],
              scroll_keys_enabled: true,
              primary_scroll_view: nil,
              default_style: nil
  end

  @cursor_marker "\e_pi:c\a"
  @fake_cursor_start "\e_pi:fc\a"
  @fake_cursor_end "\e_pi:/fc\a"
  @segment_reset "\e[0m\e]8;;\a"

  def cursor_marker, do: @cursor_marker
  def fake_cursor_start, do: @fake_cursor_start
  def fake_cursor_end, do: @fake_cursor_end
  def segment_reset, do: @segment_reset

  def render_fake_cursor(text) do
    @fake_cursor_start <> text <> @fake_cursor_end
  end

  def starts_at(s, pos, prefix) do
    pos + byte_size(prefix) <= byte_size(s) and
      binary_part(s, pos, byte_size(prefix)) == prefix
  end

  def find_sub(s, pattern, from) do
    n = byte_size(s)
    m = byte_size(pattern)

    if m == 0 do
      max(from, 0) |> min(n)
    else
      if from < 0 do
        nil
      else
        find_sub_loop(s, pattern, n, m, from)
      end
    end
  end

  defp find_sub_loop(s, pattern, n, m, i) do
    if i + m > n do
      nil
    else
      if starts_at(s, i, pattern) do
        i
      else
        find_sub_loop(s, pattern, n, m, i + 1)
      end
    end
  end

  def split_on(s, pattern) do
    m = byte_size(pattern)
    n = byte_size(s)

    if m == 0 do
      [s]
    else
      split_on_loop(s, pattern, m, n, 0, 0, [])
    end
  end

  defp split_on_loop(s, pattern, m, n, start, pos, acc) when pos <= n - m do
    if starts_at(s, pos, pattern) do
      part = binary_part(s, start, pos - start)
      split_on_loop(s, pattern, m, n, pos + m, pos + m, [part | acc])
    else
      split_on_loop(s, pattern, m, n, start, pos + 1, acc)
    end
  end

  defp split_on_loop(s, _pattern, _m, n, start, _pos, acc) do
    Enum.reverse([binary_part(s, start, n - start) | acc])
  end

  def remove_all(s, pattern) do
    split_on(s, pattern) |> Enum.join("")
  end

  def repeat(_s, n) when n <= 0, do: ""

  def repeat(s, n) do
    String.duplicate(s, n)
  end

  def strip_osc133_prefix(line) do
    n = byte_size(line)
    strip_osc133_loop(line, n, 0)
  end

  defp strip_osc133_loop(line, n, pos) do
    if starts_at(line, pos, "\e]133;") and pos + 7 < n and
         osc133_marker?(line, pos) do
      c = :binary.at(line, pos + 7)

      cond do
        c == 7 ->
          strip_osc133_loop(line, n, pos + 8)

        c == 27 and pos + 8 < n and :binary.at(line, pos + 8) == ?\\ ->
          strip_osc133_loop(line, n, pos + 9)

        true ->
          drop_prefix(line, pos)
      end
    else
      drop_prefix(line, pos)
    end
  end

  defp osc133_marker?(line, pos) do
    case :binary.at(line, pos + 6) do
      m when m in ~c"ABC" -> true
      _ -> false
    end
  end

  defp drop_prefix(line, 0), do: line
  defp drop_prefix(line, pos), do: binary_part(line, pos, byte_size(line) - pos)

  def drop_focused_fake_cursor(line) do
    case find_sub(line, @cursor_marker <> @fake_cursor_start, 0) do
      nil ->
        line

      index ->
        start = index + byte_size(@cursor_marker)
        after_start = start + byte_size(@fake_cursor_start)

        case find_sub(line, @fake_cursor_end, after_start) do
          nil ->
            binary_part(line, 0, start) <>
              binary_part(line, after_start, byte_size(line) - after_start)

          end_index ->
            binary_part(line, 0, start) <>
              binary_part(line, after_start, end_index - after_start) <>
              binary_part(
                line,
                end_index + byte_size(@fake_cursor_end),
                byte_size(line) - (end_index + byte_size(@fake_cursor_end))
              )
        end
    end
  end

  def resolve_fake_cursors(lines, show_hardware_cursor) do
    Enum.map(lines, fn line ->
      if find_sub(line, @fake_cursor_start, 0) do
        line =
          if show_hardware_cursor,
            do: drop_focused_fake_cursor(line),
            else: line

        line
        |> split_on(@fake_cursor_start)
        |> Enum.join("\e[7m")
        |> split_on(@fake_cursor_end)
        |> Enum.join("\e[27m")
      else
        line
      end
    end)
  end

  def extract_cursor_position(lines, height) do
    count = length(lines)
    viewport_top = max(0, count - height)
    arr = List.to_tuple(lines)

    case extract_cursor_loop(arr, count - 1, viewport_top) do
      {row, col, arr} ->
        {{row, col}, Tuple.to_list(arr)}

      nil ->
        {nil, lines}
    end
  end

  defp extract_cursor_loop(arr, row, viewport_top) when row >= viewport_top do
    line = elem(arr, row)

    case find_sub(line, @cursor_marker, 0) do
      nil ->
        extract_cursor_loop(arr, row - 1, viewport_top)

      index ->
        before_marker = binary_part(line, 0, index)
        col = Utils.visible_width(before_marker)
        {row, col, put_elem(arr, row, remove_all(line, @cursor_marker))}
    end
  end

  defp extract_cursor_loop(_arr, _row, _viewport_top), do: nil

  def apply_line_resets(lines) do
    Enum.map(lines, fn line ->
      line
      |> Utils.normalize_terminal_output()
      |> remove_all(@cursor_marker)
      |> Kernel.<>(@segment_reset)
    end)
  end

  def max_render_write_chars, do: 1024 * 1024

  def min_render_interval_ms, do: 16

  def new(terminal, opts \\ []) do
    Component.new(__MODULE__, %State{
      terminal: terminal,
      show_hardware_cursor: Keyword.get(opts, :show_hardware_cursor, false),
      render_lock: :atomics.new(1, []),
      last_render_ns: System.monotonic_time()
    })
  end

  def state(tui), do: Component.state(tui)

  def terminal(tui), do: state(tui).terminal

  def sleep(_tui, seconds), do: Process.sleep(trunc(seconds * 1000))

  def full_redraws(tui), do: state(tui).full_redraw_count

  def get_show_hardware_cursor(tui), do: state(tui).show_hardware_cursor

  def set_show_hardware_cursor(tui, enabled) do
    s = state(tui)

    if s.show_hardware_cursor != enabled do
      Ref.update(tui.ref, fn st -> %{st | show_hardware_cursor: enabled} end)

      if not enabled, do: Terminal.hide_cursor(s.terminal)
      request_render(tui)
    end

    :ok
  end

  def get_clear_on_shrink(tui), do: state(tui).clear_on_shrink

  def set_clear_on_shrink(tui, enabled) do
    Ref.update(tui.ref, fn s -> %{s | clear_on_shrink: enabled} end)
  end

  def get_focused_component(tui), do: state(tui).focused

  def set_focus(tui, component_or_nil) do
    s = state(tui)
    if s.focused, do: Component.set_focused(s.focused, false)
    Ref.update(tui.ref, fn st -> %{st | focused: component_or_nil} end)

    if component_or_nil, do: Component.set_focused(component_or_nil, true)
    :ok
  end

  def set_on_debug(tui, f) do
    Ref.update(tui.ref, fn s -> %{s | on_debug: f} end)
  end

  def fork_fiber(tui, fun) do
    if state(tui).fiber_switch do
      Task.start(fun)
    end

    :ok
  end

  def add_input_listener(tui, listener) do
    id = make_ref()

    Ref.update(tui.ref, fn s ->
      %{s | input_listeners: [{id, listener} | s.input_listeners]}
    end)

    fn ->
      Ref.update(tui.ref, fn s ->
        %{
          s
          | input_listeners:
              Enum.reject(s.input_listeners, fn {i, _} -> i == id end)
        }
      end)
    end
  end

  def before_terminal_start(_tui), do: :ok
  def after_terminal_start(_tui), do: :ok

  def before_terminal_stop(tui) do
    s = state(tui)

    if s.previous_lines != [] do
      term = s.terminal
      Terminal.write(term, " ")
      target_row = length(s.previous_lines)
      line_diff = target_row - s.hardware_cursor_row

      cond do
        line_diff > 0 -> Terminal.write(term, "\e[#{line_diff}B")
        line_diff < 0 -> Terminal.write(term, "\e[#{-line_diff}A")
        true -> :ok
      end

      Terminal.write(term, "\r\n")
    end

    :ok
  end

  def after_terminal_stop(_tui), do: :ok

  def start(tui) do
    mod = tui.module
    s0 = state(tui)

    Ref.put(tui.ref, %{
      s0
      | stopped: false,
        fiber_switch: true,
        render_requested: false
    })

    mod.before_terminal_start(tui)
    term = s0.terminal
    pid = spawn_link(fn -> render_loop(tui) end)
    Ref.update(tui.ref, fn s -> %{s | loop_pid: pid} end)

    on_input =
      if term.mod == AgentTui.Terminal do
        fn data -> send(pid, {:tui_input, data}) end
      else
        fn data -> handle_terminal_input(tui, data) end
      end

    Terminal.start(term, on_input, fn -> request_render(tui) end)
    mod.after_terminal_start(tui)
    Terminal.hide_cursor(term)
    request_render(tui)
    :ok
  end

  def stop(tui) do
    mod = tui.module
    s0 = state(tui)
    Ref.update(tui.ref, fn s -> %{s | stopped: true} end)

    if s0.loop_pid do
      send(s0.loop_pid, {:tui_stop, self()})

      receive do
        :tui_stopped -> :ok
      after
        1000 -> :ok
      end
    end

    mod.before_terminal_stop(tui)
    s1 = state(tui)
    Terminal.show_cursor(s1.terminal)
    Terminal.stop(s1.terminal)
    mod.after_terminal_stop(tui)
    :ok
  end

  def request_render(tui) do
    Ref.update(tui.ref, fn s -> %{s | render_requested: true} end)
    :ok
  end

  def render_now(tui) do
    with_render_lock(tui, fn -> tui.module.do_render(tui) end)
  end

  def reset_render_state(tui) do
    Ref.update(tui.ref, fn s ->
      %{
        s
        | previous_lines: [],
          previous_width: -1,
          previous_height: -1,
          cursor_row: 0,
          hardware_cursor_row: 0,
          max_lines_rendered: 0,
          previous_viewport_top: 0
      }
    end)
  end

  def handle_terminal_input(tui, data) do
    s = state(tui)

    if not s.stopped do
      {current, consumed} =
        run_listeners(s.input_listeners, data, s.input_listeners == [])

      if not consumed and current != "" do
        cond do
          is_function(s.on_debug) and Keys.matches_key(current, "shift+ctrl+d") ->
            s.on_debug.()

          true ->
            case s.focused do
              %Component{} = c ->
                Component.handle_input(c, current)
                with_render_lock(tui, fn -> tui.module.do_render(tui) end)

              nil ->
                :ok
            end
        end
      end
    end

    :ok
  end

  def render(tui, width), do: Component.container_render(tui, width)

  def invalidate(tui), do: Component.invalidate_children(tui)

  def do_render(tui) do
    s = state(tui)

    if not s.stopped do
      Ref.update(tui.ref, fn st ->
        %{st | render_requested: false, last_render_ns: System.monotonic_time()}
      end)

      s = state(tui)
      term = s.terminal
      width = Terminal.columns(term)
      height = Terminal.rows(term)

      width_changed = s.previous_width != 0 and s.previous_width != width
      height_changed = s.previous_height != 0 and s.previous_height != height

      previous_buffer_length =
        if s.previous_height > 0,
          do: s.previous_viewport_top + s.previous_height,
          else: height

      prev_viewport_top =
        if height_changed,
          do: max(0, previous_buffer_length - height),
          else: s.previous_viewport_top

      new_lines =
        render(tui, width)
        |> Enum.map(&strip_osc133_prefix/1)
        |> resolve_fake_cursors(s.show_hardware_cursor)

      {cursor_pos, new_lines} = extract_cursor_position(new_lines, height)
      new_lines = apply_line_resets(new_lines)

      ctx = %{
        tui: tui,
        terminal: term,
        width: width,
        height: height,
        new_lines: new_lines,
        cursor_pos: cursor_pos,
        state: s
      }

      cond do
        s.previous_lines == [] and not width_changed and not height_changed ->
          full_render(ctx, false)

        width_changed or height_changed ->
          full_render(ctx, true)

        s.clear_on_shrink and length(new_lines) < s.max_lines_rendered ->
          full_render(ctx, true)

        true ->
          render_diff(ctx, prev_viewport_top)
      end
    end

    :ok
  end

  defp run_listeners([], current, consumed), do: {current, consumed}

  defp run_listeners([{_, listener} | rest], current, consumed) do
    case listener.(current) do
      :consume -> {current, true}
      {:rewrite, s} -> run_listeners(rest, s, consumed)
      :continue -> run_listeners(rest, current, consumed)
    end
  end

  defp with_render_lock(tui, fun) do
    lock = state(tui).render_lock
    acquire_render_lock(lock)
    fun.()
    release_render_lock(lock)
  end

  defp acquire_render_lock(lock) do
    unless :atomics.compare_exchange(lock, 1, 0, 1) == :ok do
      Process.sleep(1)
      acquire_render_lock(lock)
    end

    :ok
  end

  defp release_render_lock(lock), do: :atomics.put(lock, 1, 0)

  defp render_loop(tui) do
    s = state(tui)

    if s.stopped do
      :ok
    else
      if s.render_requested do
        now = System.monotonic_time()

        elapsed_ms =
          System.convert_time_unit(
            now - s.last_render_ns,
            :native,
            :millisecond
          )

        lock = s.render_lock

        if elapsed_ms >= min_render_interval_ms() and
             :atomics.compare_exchange(lock, 1, 0, 1) == :ok do
          tui.module.do_render(tui)
          release_render_lock(lock)
        end
      end

      receive do
        {:tui_input, data} ->
          handle_terminal_input(tui, data)
          render_loop(tui)

        {:tui_stop, from} ->
          send(from, :tui_stopped)
          :ok
      after
        4 ->
          render_loop(tui)
      end
    end
  end

  defp writer_new, do: {[], 0}

  defp writer_append({acc, size}, data) do
    size = size + byte_size(data)
    w = {[data | acc], size}
    if size >= max_render_write_chars(), do: {:flushed, w}, else: {:pending, w}
  end

  defp writer_flush({acc, size}, terminal) do
    if size > 0 do
      Terminal.write(terminal, acc |> Enum.reverse() |> IO.iodata_to_binary())
    end

    writer_new()
  end

  defp full_render(ctx, clear) do
    %{
      tui: tui,
      terminal: term,
      new_lines: new_lines,
      cursor_pos: cursor_pos,
      height: height
    } = ctx

    new_count = length(new_lines)

    Ref.update(tui.ref, fn s ->
      %{s | full_redraw_count: s.full_redraw_count + 1}
    end)

    w = {:pending, writer_new()}

    w = append(w, "\e[?2026h")
    w = if clear, do: append(w, "\e[2J\e[H\e[3J"), else: w

    w =
      new_lines
      |> Enum.with_index()
      |> Enum.reduce(w, fn {line, i}, w ->
        w = if i > 0, do: append(w, "\r\n"), else: w
        append(w, line)
      end)

    w = append(w, "\e[?2026l")

    case w do
      {:pending, w} -> writer_flush(w, term)
      {:flushed, w} -> writer_flush(w, term)
    end

    Ref.update(tui.ref, fn s ->
      cursor_row = max(0, new_count - 1)

      s = %{
        s
        | cursor_row: cursor_row,
          hardware_cursor_row: cursor_row,
          max_lines_rendered:
            if(clear, do: new_count, else: max(s.max_lines_rendered, new_count))
      }

      buffer_length = max(height, new_count)
      %{s | previous_viewport_top: max(0, buffer_length - height)}
    end)

    position_hardware_cursor(tui, cursor_pos, new_count)

    Ref.update(tui.ref, fn s ->
      %{
        s
        | previous_lines: new_lines,
          previous_width: ctx.width,
          previous_height: height
      }
    end)

    :ok
  end

  defp append({kind, w}, data) do
    case writer_append(w, data) do
      {:pending, w} -> {kind, w}
      {:flushed, w} -> {:flushed, w}
    end
  end

  defp render_diff(ctx, prev_viewport_top0) do
    %{tui: tui, new_lines: new_lines, height: height} = ctx
    s = ctx.state
    previous_lines = s.previous_lines
    new_count = length(new_lines)
    prev_count = length(previous_lines)

    {first_changed, last_changed} = changed_range(previous_lines, new_lines)
    appended_lines = new_count > prev_count

    {first_changed, last_changed} =
      if appended_lines do
        first_changed =
          if first_changed == -1, do: prev_count, else: first_changed

        {first_changed, new_count - 1}
      else
        {first_changed, last_changed}
      end

    append_start =
      appended_lines and first_changed == prev_count and first_changed > 0

    cond do
      first_changed == -1 ->
        position_hardware_cursor(tui, ctx.cursor_pos, new_count)

        Ref.update(tui.ref, fn st ->
          %{
            st
            | previous_viewport_top: prev_viewport_top0,
              previous_height: height
          }
        end)

        :ok

      first_changed >= new_count ->
        render_shrink(
          Map.merge(ctx, %{
            prev_viewport_top: prev_viewport_top0,
            first_changed: first_changed,
            append_start: append_start
          })
        )

      true ->
        if first_changed < prev_viewport_top0 do
          full_render(ctx, true)
        else
          render_partial(
            Map.merge(ctx, %{
              prev_viewport_top: prev_viewport_top0,
              first_changed: first_changed,
              last_changed: last_changed,
              append_start: append_start
            })
          )
        end
    end
  end

  defp render_shrink(ctx) do
    %{tui: tui, terminal: term, new_lines: new_lines, height: height} = ctx
    s = ctx.state
    new_count = length(new_lines)
    prev_count = length(s.previous_lines)
    prev_viewport_top = ctx.prev_viewport_top

    if prev_count > new_count do
      w = {:pending, writer_new()}
      target_row = max(0, new_count - 1)

      if target_row >= prev_viewport_top do
        line_diff =
          target_row - prev_viewport_top -
            (s.hardware_cursor_row - prev_viewport_top)

        w =
          cond do
            line_diff > 0 -> append(w, "\e[#{line_diff}B")
            line_diff < 0 -> append(w, "\e[#{-line_diff}A")
            true -> w
          end

        w = append(w, "\r")
        extra_lines = prev_count - new_count

        if extra_lines <= height do
          clear_start_offset = if new_count == 0, do: 0, else: 1

          w =
            if extra_lines > 0 and clear_start_offset > 0,
              do: append(w, "\e[#{clear_start_offset}B"),
              else: w

          w =
            Enum.reduce(0..(extra_lines - 1), w, fn i, w ->
              w = append(w, "\r\e[2K")
              if i < extra_lines - 1, do: append(w, "\e[1B"), else: w
            end)

          move_back = max(0, extra_lines - 1 + clear_start_offset)
          w = if move_back > 0, do: append(w, "\e[#{move_back}A"), else: w
          w = append(w, "\e[?2026l")
          flush(w, term)

          Ref.update(tui.ref, fn st ->
            %{st | cursor_row: target_row, hardware_cursor_row: target_row}
          end)
        else
          full_render(ctx, true)
        end
      else
        full_render(ctx, true)
      end
    end

    position_hardware_cursor(tui, ctx.cursor_pos, new_count)

    Ref.update(tui.ref, fn st ->
      %{
        st
        | previous_lines: new_lines,
          previous_width: ctx.width,
          previous_height: height,
          previous_viewport_top: ctx.prev_viewport_top
      }
    end)

    :ok
  end

  defp render_partial(ctx) do
    %{
      tui: tui,
      terminal: term,
      width: width,
      height: height,
      new_lines: new_lines,
      first_changed: first_changed,
      last_changed: last_changed,
      append_start: append_start
    } = ctx

    s = ctx.state
    new_count = length(new_lines)
    prev_count = length(s.previous_lines)
    prev_viewport_top0 = ctx.prev_viewport_top
    hardware_cursor_row0 = s.hardware_cursor_row

    w = {:pending, writer_new()}
    w = append(w, "\e[?2026h")

    prev_viewport_bottom = prev_viewport_top0 + height - 1

    move_target_row =
      if append_start, do: first_changed - 1, else: first_changed

    {w, prev_viewport_top, viewport_top, hw_cursor} =
      if move_target_row > prev_viewport_bottom do
        current_screen_row =
          max(0, min(height - 1, hardware_cursor_row0 - prev_viewport_top0))

        move_to_bottom = height - 1 - current_screen_row

        w =
          if move_to_bottom > 0, do: append(w, "\e[#{move_to_bottom}B"), else: w

        scroll = move_target_row - prev_viewport_bottom
        w = append(w, repeat("\r\n", scroll))

        {w, prev_viewport_top0 + scroll, prev_viewport_top0 + scroll,
         move_target_row}
      else
        {w, prev_viewport_top0, prev_viewport_top0, hardware_cursor_row0}
      end

    line_diff = move_target_row - viewport_top - (hw_cursor - prev_viewport_top)

    w =
      cond do
        line_diff > 0 -> append(w, "\e[#{line_diff}B")
        line_diff < 0 -> append(w, "\e[#{-line_diff}A")
        true -> w
      end

    w = append(w, if(append_start, do: "\r\n", else: "\r"))

    render_end = min(last_changed, new_count - 1)

    {w, width_exceeded} =
      render_partial_lines(w, new_lines, first_changed, render_end, width)

    if width_exceeded do
      stop(tui)

      raise ArgumentError,
            "Rendered line #{width_exceeded} exceeds terminal width " <>
              "(#{Utils.visible_width(Enum.at(new_lines, width_exceeded))} > #{width})"
    end

    {final_cursor_row, w} =
      if prev_count > new_count do
        {final_cursor_row, w} =
          if render_end < new_count - 1 do
            move_down = new_count - 1 - render_end
            {new_count - 1, append(w, "\e[#{move_down}B")}
          else
            {render_end, w}
          end

        extra_lines = prev_count - new_count

        w =
          Enum.reduce(new_count..(prev_count - 1), w, fn _i, w ->
            append(w, "\r\n\e[2K")
          end)

        w = append(w, "\e[#{extra_lines}A")
        {final_cursor_row, w}
      else
        {render_end, w}
      end

    w = append(w, "\e[?2026l")
    flush(w, term)

    Ref.update(tui.ref, fn st ->
      st = %{
        st
        | cursor_row: max(0, new_count - 1),
          hardware_cursor_row: final_cursor_row,
          max_lines_rendered: max(st.max_lines_rendered, new_count)
      }

      %{
        st
        | previous_viewport_top:
            max(prev_viewport_top, final_cursor_row - height + 1)
      }
    end)

    position_hardware_cursor(tui, ctx.cursor_pos, new_count)

    Ref.update(tui.ref, fn st ->
      %{
        st
        | previous_lines: new_lines,
          previous_width: width,
          previous_height: height
      }
    end)

    :ok
  end

  defp render_partial_lines(w, new_lines, i, render_end, width)
       when i <= render_end do
    if Utils.visible_width(Enum.at(new_lines, i)) > width do
      {w, i}
    else
      w = if i > 0, do: w, else: w
      w = append(w, "\e[2K")
      w = append(w, Enum.at(new_lines, i))
      render_partial_lines(w, new_lines, i + 1, render_end, width)
    end
  end

  defp render_partial_lines(w, _new_lines, _i, _render_end, _width),
    do: {w, nil}

  defp flush({:pending, w}, terminal), do: writer_flush(w, terminal)
  defp flush({:flushed, w}, terminal), do: writer_flush(w, terminal)

  defp changed_range(previous_lines, new_lines) do
    max_lines = max(length(new_lines), length(previous_lines))

    0..(max_lines - 1)
    |> Enum.reduce({-1, -1}, fn i, {first, last} ->
      old_line =
        if i < length(previous_lines), do: Enum.at(previous_lines, i), else: ""

      new_line = if i < length(new_lines), do: Enum.at(new_lines, i), else: ""

      if old_line != new_line do
        first = if first == -1, do: i, else: first
        {first, i}
      else
        {first, last}
      end
    end)
  end

  defp position_hardware_cursor(tui, cursor_pos, total_lines) do
    s = state(tui)
    term = s.terminal

    case cursor_pos do
      nil ->
        Terminal.hide_cursor(term)

      {row, col} ->
        if total_lines <= 0 do
          Terminal.hide_cursor(term)
        else
          target_row = max(0, min(row, total_lines - 1))
          target_col = max(0, col)
          row_delta = target_row - s.hardware_cursor_row

          buf =
            cond do
              row_delta > 0 -> "\e[#{row_delta}B"
              row_delta < 0 -> "\e[#{-row_delta}A"
              true -> ""
            end <> "\e[#{target_col + 1}G"

          Terminal.write(term, buf)

          Ref.update(tui.ref, fn st ->
            %{st | hardware_cursor_row: target_row}
          end)

          if s.show_hardware_cursor,
            do: Terminal.show_cursor(term),
            else: Terminal.hide_cursor(term)
        end
    end

    :ok
  end
end
