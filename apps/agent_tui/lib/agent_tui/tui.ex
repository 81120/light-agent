defmodule AgentTui.Tui do
  @moduledoc false

  use GenServer

  alias AgentTui.{Component, Env, Keys, Terminal, Utils}

  defmodule State do
    defstruct module: AgentTui.Tui,
              terminal: nil,
              stopped: true,
              show_hardware_cursor: false,
              clear_on_shrink: false,
              full_redraw_count: 0,
              render_scheduled: false,
              last_render_ns: 0,
              focused: nil,
              input_listeners: [],
              on_debug: nil,
              components: %{},
              next_id: 1,
              intervals: %{},
              children: [],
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

  def start_link(terminal, opts \\ []) do
    GenServer.start_link(__MODULE__, {terminal, opts})
  end

  @impl true
  def init({terminal, opts}) do
    {:ok,
     %State{
       module: Keyword.get(opts, :module, __MODULE__),
       terminal: terminal,
       show_hardware_cursor: Keyword.get(opts, :show_hardware_cursor, false),
       last_render_ns: System.monotonic_time()
     }}
  end

  def register(tui, module, opts \\ []) do
    GenServer.call(tui, {:register_component, module, module.init(opts)})
  end

  def render_component(tui, %Component{} = component, width),
    do: GenServer.call(tui, {:render_component, component, width})

  def handle_input(tui, %Component{} = component, data),
    do: GenServer.call(tui, {:component_input, component, data})

  def state(tui), do: GenServer.call(tui, :tui_state)

  def terminal(tui), do: state(tui).terminal

  def sleep(_tui, seconds), do: Process.sleep(trunc(seconds * 1000))

  def full_redraws(tui), do: state(tui).full_redraw_count

  def get_show_hardware_cursor(tui), do: state(tui).show_hardware_cursor

  def set_show_hardware_cursor(tui, enabled),
    do: GenServer.call(tui, {:set_show_hardware_cursor, enabled})

  def get_clear_on_shrink(tui), do: state(tui).clear_on_shrink

  def set_clear_on_shrink(tui, enabled),
    do: GenServer.call(tui, {:set_clear_on_shrink, enabled})

  def get_focused_component(tui), do: state(tui).focused

  def set_focus(tui, component_or_nil),
    do: GenServer.call(tui, {:set_focus, component_or_nil})

  def set_on_debug(tui, f), do: GenServer.call(tui, {:set_on_debug, f})

  def fork_fiber(tui, fun), do: GenServer.cast(tui, {:fork_fiber, fun})

  def add_input_listener(tui, listener),
    do: GenServer.call(tui, {:add_input_listener, listener})

  def before_terminal_start(s), do: s
  def after_terminal_start(s), do: s

  def before_terminal_stop(s) do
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

    s
  end

  def after_terminal_stop(s), do: s

  def start(tui), do: GenServer.call(tui, :tui_start)

  def stop(tui), do: GenServer.call(tui, :tui_stop)

  def request_render(tui), do: send(tui, :request_render)

  def render_now(tui), do: GenServer.call(tui, :render_now)

  def reset_render_state(tui), do: GenServer.call(tui, :reset_render_state)

  def invalidate(tui), do: send(tui, :invalidate)

  def make_env(s) do
    Env.make(
      Terminal.rows(s.terminal),
      Terminal.columns(s.terminal),
      s.components
    )
  end

  def flush_render_updates(s) do
    %{s | components: Map.merge(s.components, Env.take_updates())}
  end

  @impl true
  def handle_call({:register_component, module, component_state}, _from, s) do
    id = s.next_id
    component = %Component{id: id, module: module, tui: self()}

    {:reply, component,
     %{
       s
       | components: Map.put(s.components, id, {module, component_state}),
         next_id: id + 1
     }}
  end

  def handle_call({:component_state, id}, _from, s) do
    case Map.fetch(s.components, id) do
      {:ok, {_module, component_state}} -> {:reply, component_state, s}
      :error -> {:reply, nil, s}
    end
  end

  def handle_call({:render_component, component, width}, _from, s) do
    env = make_env(s)
    Env.clear_updates()
    lines = Env.render_component(env, component, width)
    {:reply, lines, flush_render_updates(s)}
  end

  def handle_call({:component_input, component, data}, _from, s) do
    case Map.fetch(s.components, component.id) do
      {:ok, {module, component_state}} ->
        if function_exported?(module, :handle_input, 3) do
          env = make_env(s)
          Env.clear_updates()
          component_state = module.handle_input(component_state, data, env)

          components =
            s.components
            |> Map.merge(Env.take_updates())
            |> Map.put(component.id, {module, component_state})

          {:reply, :ok, %{s | components: components}}
        else
          {:reply, :ok, s}
        end

      :error ->
        {:reply, :ok, s}
    end
  end

  def handle_call(:tui_state, _from, s), do: {:reply, s, s}

  def handle_call({:set_show_hardware_cursor, enabled}, _from, s) do
    if s.show_hardware_cursor != enabled do
      s = %{s | show_hardware_cursor: enabled}
      if not enabled, do: Terminal.hide_cursor(s.terminal)
      {:reply, :ok, schedule_render(s)}
    else
      {:reply, :ok, s}
    end
  end

  def handle_call({:set_clear_on_shrink, enabled}, _from, s) do
    {:reply, :ok, %{s | clear_on_shrink: enabled}}
  end

  def handle_call({:set_focus, component}, _from, s) do
    s = apply_focused(s, s.focused, false)
    s = %{s | focused: component}
    s = apply_focused(s, component, true)
    {:reply, :ok, s}
  end

  def handle_call({:set_on_debug, f}, _from, s) do
    {:reply, :ok, %{s | on_debug: f}}
  end

  def handle_call({:module_call, msg}, _from, s) do
    if function_exported?(s.module, :handle_msg, 2) do
      s.module.handle_msg(msg, s)
    else
      {:reply, {:error, :unknown_call}, s}
    end
  end

  def handle_call({:add_input_listener, listener}, _from, s) do
    id = make_ref()
    s = %{s | input_listeners: s.input_listeners ++ [{id, listener}]}

    remover = fn -> GenServer.cast(self(), {:remove_input_listener, id}) end

    {:reply, remover, s}
  end

  def handle_call(:tui_start, _from, s) do
    mod = s.module
    s = %{s | stopped: false}
    s = mod.before_terminal_start(s)

    me = self()
    on_input = fn data -> send(me, {:terminal_input, data}) end
    on_resize = fn -> send(me, :request_render) end

    Terminal.start(s.terminal, on_input, on_resize)
    s = mod.after_terminal_start(s)
    Terminal.hide_cursor(s.terminal)
    {:reply, :ok, schedule_render(s)}
  end

  def handle_call(:tui_stop, _from, s) do
    {:reply, :ok, do_stop(s)}
  end

  def handle_call(:render_now, _from, s) do
    {:reply, :ok, s.module.do_render(s)}
  end

  def handle_call(:reset_render_state, _from, s) do
    {:reply, :ok,
     %{
       s
       | previous_lines: [],
         previous_width: -1,
         previous_height: -1,
         cursor_row: 0,
         hardware_cursor_row: 0,
         max_lines_rendered: 0,
         previous_viewport_top: 0
     }}
  end

  @impl true
  def handle_cast({:update_component, id, fun}, s) do
    case Map.fetch(s.components, id) do
      {:ok, {module, component_state}} ->
        s = %{
          s
          | components:
              Map.put(s.components, id, {module, fun.(component_state)})
        }

        {:noreply, schedule_render(s)}

      :error ->
        {:noreply, s}
    end
  end

  def handle_cast({:remove_input_listener, id}, s) do
    {:noreply,
     %{
       s
       | input_listeners:
           Enum.reject(s.input_listeners, fn {i, _} -> i == id end)
     }}
  end

  def handle_cast({:fork_fiber, fun}, s) do
    unless s.stopped, do: Task.start(fun)
    {:noreply, s}
  end

  @impl true
  def handle_info({:terminal_input, data}, s) do
    {:noreply, handle_terminal_input(s, data)}
  end

  def handle_info(:request_render, s) do
    {:noreply, schedule_render(s)}
  end

  def handle_info(:maybe_render, s) do
    if s.stopped do
      {:noreply, %{s | render_scheduled: false}}
    else
      elapsed_ms =
        System.convert_time_unit(
          System.monotonic_time() - s.last_render_ns,
          :native,
          :millisecond
        )

      if elapsed_ms >= min_render_interval_ms() do
        {:noreply, s.module.do_render(%{s | render_scheduled: false})}
      else
        Process.send_after(
          self(),
          :maybe_render,
          max(1, min_render_interval_ms() - elapsed_ms)
        )

        {:noreply, s}
      end
    end
  end

  def handle_info({:start_interval, id, interval_ms}, s) do
    if Map.has_key?(s.components, id) do
      {:noreply, schedule_interval(s, id, interval_ms)}
    else
      {:noreply, s}
    end
  end

  def handle_info({:stop_interval, id}, s) do
    case Map.get(s.intervals, id) do
      {timer, _ms} -> Process.cancel_timer(timer)
      nil -> :ok
    end

    {:noreply, %{s | intervals: Map.delete(s.intervals, id)}}
  end

  def handle_info({:interval_tick, id}, s) do
    case Map.fetch(s.intervals, id) do
      {:ok, {_timer, ms}} ->
        case Map.fetch(s.components, id) do
          {:ok, {module, component_state}} ->
            component_state =
              if function_exported?(module, :tick, 1),
                do: module.tick(component_state),
                else: component_state

            s = %{
              s
              | components: Map.put(s.components, id, {module, component_state})
            }

            timer = Process.send_after(self(), {:interval_tick, id}, ms)
            s = %{s | intervals: Map.put(s.intervals, id, {timer, ms})}
            {:noreply, schedule_render(s)}

          :error ->
            {:noreply, s}
        end

      :error ->
        {:noreply, s}
    end
  end

  def handle_info(:invalidate, s) do
    components =
      Map.new(s.components, fn {id, {module, component_state}} ->
        if function_exported?(module, :invalidate, 1) do
          {id, {module, module.invalidate(component_state)}}
        else
          {id, {module, component_state}}
        end
      end)

    {:noreply, schedule_render(%{s | components: components})}
  end

  defp do_stop(s) do
    mod = s.module
    s = %{s | stopped: true}
    s = mod.before_terminal_stop(s)
    Terminal.show_cursor(s.terminal)
    Terminal.stop(s.terminal)
    mod.after_terminal_stop(s)
  end

  defp schedule_render(s) do
    if s.render_scheduled do
      s
    else
      Process.send_after(self(), :maybe_render, min_render_interval_ms())
      %{s | render_scheduled: true}
    end
  end

  defp schedule_interval(s, id, ms) do
    case Map.get(s.intervals, id) do
      {timer, _} -> Process.cancel_timer(timer)
      nil -> :ok
    end

    timer = Process.send_after(self(), {:interval_tick, id}, ms)
    %{s | intervals: Map.put(s.intervals, id, {timer, ms})}
  end

  defp apply_focused(s, component, focused) do
    case component do
      %Component{id: id, module: module} ->
        case Map.fetch(s.components, id) do
          {:ok, {^module, component_state}} ->
            if function_exported?(module, :set_focused, 2) do
              %{
                s
                | components:
                    Map.put(
                      s.components,
                      id,
                      {module, module.set_focused(component_state, focused)}
                    )
              }
            else
              s
            end

          _ ->
            s
        end

      nil ->
        s
    end
  end

  defp handle_terminal_input(s, data) do
    if s.stopped do
      s
    else
      {consumed, s} =
        if s.module == AgentTui.TuiAltScreen do
          AgentTui.TuiAltScreen.handle_input(s, data)
        else
          {false, s}
        end

      if consumed do
        s
      else
        {current, consumed} = run_listeners(s.input_listeners, data)

        if consumed or current == "" do
          s
        else
          cond do
            is_function(s.on_debug) and
                Keys.matches_key(current, "shift+ctrl+d") ->
              s.on_debug.()
              s

            true ->
              case s.focused do
                %Component{} = c ->
                  s = dispatch_input(s, c, current)
                  s.module.do_render(s)

                nil ->
                  s
              end
          end
        end
      end
    end
  end

  defp dispatch_input(s, %Component{id: id, module: module}, data) do
    if function_exported?(module, :handle_input, 3) do
      case Map.fetch(s.components, id) do
        {:ok, {^module, component_state}} ->
          env = make_env(s)
          Env.clear_updates()
          component_state = module.handle_input(component_state, data, env)

          components =
            s.components
            |> Map.merge(Env.take_updates())
            |> Map.put(id, {module, component_state})

          %{s | components: components}

        :error ->
          s
      end
    else
      s
    end
  end

  defp run_listeners(listeners, data), do: run_listeners(listeners, data, false)

  defp run_listeners([], current, consumed), do: {current, consumed}

  defp run_listeners([{_, listener} | rest], current, consumed) do
    case listener.(current) do
      :consume -> {current, true}
      {:rewrite, data} -> run_listeners(rest, data, consumed)
      :continue -> run_listeners(rest, current, consumed)
    end
  end

  def do_render(s) do
    if s.stopped do
      s
    else
      Env.clear_updates()
      s = do_render_frame(s)
      flush_render_updates(s)
    end
  end

  defp do_render_frame(s) do
    s = %{s | last_render_ns: System.monotonic_time()}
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

    {new_lines, s} = render_children(s, width)

    new_lines =
      new_lines
      |> Enum.map(&strip_osc133_prefix/1)
      |> resolve_fake_cursors(s.show_hardware_cursor)

    {cursor_pos, new_lines} = extract_cursor_position(new_lines, height)
    new_lines = apply_line_resets(new_lines)

    ctx = %{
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

  defp render_children(s, width) do
    env = make_env(s)

    lines =
      Enum.flat_map(s.children, fn child ->
        Env.render_component(env, child, max(1, width))
      end)

    {lines, s}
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

  defp append({kind, w}, data) do
    case writer_append(w, data) do
      {:pending, w} -> {kind, w}
      {:flushed, w} -> {:flushed, w}
    end
  end

  defp flush({:pending, w}, terminal), do: writer_flush(w, terminal)
  defp flush({:flushed, w}, terminal), do: writer_flush(w, terminal)

  defp full_render(ctx, clear) do
    %{
      terminal: term,
      width: width,
      height: height,
      new_lines: new_lines,
      cursor_pos: cursor_pos,
      state: s
    } = ctx

    new_count = length(new_lines)
    s = %{s | full_redraw_count: s.full_redraw_count + 1}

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

    flush(w, term)

    cursor_row = max(0, new_count - 1)

    s = %{
      s
      | cursor_row: cursor_row,
        hardware_cursor_row: cursor_row,
        max_lines_rendered:
          if(clear, do: new_count, else: max(s.max_lines_rendered, new_count))
    }

    buffer_length = max(height, new_count)
    s = %{s | previous_viewport_top: max(0, buffer_length - height)}

    s = position_hardware_cursor(s, cursor_pos, new_count)

    %{
      s
      | previous_lines: new_lines,
        previous_width: width,
        previous_height: height
    }
  end

  defp render_diff(ctx, prev_viewport_top0) do
    %{new_lines: new_lines, height: height} = ctx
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
        s = position_hardware_cursor(s, ctx.cursor_pos, new_count)

        %{
          s
          | previous_viewport_top: prev_viewport_top0,
            previous_height: height
        }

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
    %{terminal: term, new_lines: new_lines, height: height} = ctx
    s = ctx.state
    new_count = length(new_lines)
    prev_count = length(s.previous_lines)
    prev_viewport_top = ctx.prev_viewport_top

    s =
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
              line_diff < 0 -> append(w, "\e[#{line_diff}A")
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

            %{s | cursor_row: target_row, hardware_cursor_row: target_row}
          else
            full_render(ctx, true)
          end
        else
          full_render(ctx, true)
        end
      else
        s
      end

    s = position_hardware_cursor(s, ctx.cursor_pos, new_count)

    %{
      s
      | previous_lines: new_lines,
        previous_width: ctx.width,
        previous_height: height,
        previous_viewport_top: ctx.prev_viewport_top
    }
  end

  defp render_partial(ctx) do
    %{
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
      do_stop(s)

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

    s = %{
      s
      | cursor_row: max(0, new_count - 1),
        hardware_cursor_row: final_cursor_row,
        max_lines_rendered: max(s.max_lines_rendered, new_count)
    }

    s = %{
      s
      | previous_viewport_top:
          max(prev_viewport_top, final_cursor_row - height + 1)
    }

    s = position_hardware_cursor(s, ctx.cursor_pos, new_count)

    %{
      s
      | previous_lines: new_lines,
        previous_width: width,
        previous_height: height
    }
  end

  defp render_partial_lines(w, new_lines, i, render_end, width)
       when i <= render_end do
    if Utils.visible_width(Enum.at(new_lines, i)) > width do
      {w, i}
    else
      w = append(w, "\e[2K")
      w = append(w, Enum.at(new_lines, i))
      render_partial_lines(w, new_lines, i + 1, render_end, width)
    end
  end

  defp render_partial_lines(w, _new_lines, _i, _render_end, _width),
    do: {w, nil}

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

  defp position_hardware_cursor(s, cursor_pos, total_lines) do
    term = s.terminal

    case cursor_pos do
      nil ->
        Terminal.hide_cursor(term)
        s

      {row, col} ->
        if total_lines <= 0 do
          Terminal.hide_cursor(term)
          s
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

          s = %{s | hardware_cursor_row: target_row}

          if s.show_hardware_cursor,
            do: Terminal.show_cursor(term),
            else: Terminal.hide_cursor(term)

          s
        end
    end
  end
end
