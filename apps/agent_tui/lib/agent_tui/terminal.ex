defmodule AgentTui.Terminal do
  use GenServer

  alias AgentTui.{StdinBuffer, Utils}

  defmodule State do
    defstruct running: false,
              on_input: nil,
              on_resize: nil,
              saved_stty: nil,
              saved_encoding: nil,
              size_cache: nil,
              progress_active: false,
              escape_timeout_ms: 10,
              port: nil,
              buffer: nil,
              flush_timer: nil,
              keepalive_timer: nil,
              tty_path: :unresolved
  end

  @default_ssh_escape_timeout_ms 100
  @progress_active_sequence "\e]9;4;3\a"
  @progress_clear_sequence "\e]9;4;0\a"

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts)
  end

  def start(terminal, on_input, on_resize),
    do: GenServer.call(terminal, {:terminal_start, on_input, on_resize})

  def stop(terminal), do: GenServer.call(terminal, :terminal_stop)

  def write(terminal, data),
    do: GenServer.call(terminal, {:terminal_write, data})

  def columns(terminal), do: GenServer.call(terminal, :terminal_columns)

  def rows(terminal), do: GenServer.call(terminal, :terminal_rows)

  def kitty_protocol_active(terminal),
    do: GenServer.call(terminal, :terminal_kitty_protocol_active)

  def move_by(terminal, lines) when lines > 0,
    do: write(terminal, "\e[#{lines}B")

  def move_by(terminal, lines) when lines < 0,
    do: write(terminal, "\e[#{-lines}A")

  def move_by(_terminal, 0), do: :ok

  def hide_cursor(terminal), do: write(terminal, "\e[?25l")

  def show_cursor(terminal), do: write(terminal, "\e[?25h")

  def clear_line(terminal), do: write(terminal, "\e[K")

  def clear_from_cursor(terminal), do: write(terminal, "\e[J")

  def clear_screen(terminal), do: write(terminal, "\e[2J\e[H")

  def set_title(terminal, title) do
    write(terminal, "\e]0;" <> Utils.replace_control_characters(title) <> "\a")
  end

  def set_progress(terminal, active),
    do: GenServer.call(terminal, {:terminal_set_progress, active})

  @impl true
  def init(_opts) do
    Process.flag(:trap_exit, true)
    {:ok, %State{escape_timeout_ms: resolve_escape_timeout_ms()}}
  end

  @impl true
  def handle_call({:terminal_start, on_input, on_resize}, _from, s) do
    saved = stty_save(s)
    stty_raw(s)
    saved_encoding = set_raw_stdio_encoding()

    port = Port.open({:fd, 0, 1}, [:binary, :in])

    install_winch_handler(self())
    size_cache = refresh_size(s)

    s = %{
      s
      | running: true,
        on_input: on_input,
        on_resize: on_resize,
        saved_stty: saved,
        saved_encoding: saved_encoding,
        port: port,
        size_cache: size_cache
    }

    buffer =
      StdinBuffer.create(
        fn data -> terminal_input(s, data) end,
        fn content ->
          terminal_input(s, "\e[200~" <> content <> "\e[201~")
        end
      )

    s = %{s | buffer: buffer}
    do_write("\e[?2004h")
    keepalive_timer = Process.send_after(self(), :keepalive, 1000)
    {:reply, :ok, %{s | keepalive_timer: keepalive_timer}}
  end

  def handle_call(:terminal_stop, _from, s) do
    s = cleanup(s)
    do_write("\e[?2004l")
    {:reply, :ok, %{s | on_input: nil, on_resize: nil, running: false}}
  end

  def handle_call({:terminal_write, data}, _from, s) do
    do_write(data)
    {:reply, :ok, s}
  end

  def handle_call(:terminal_columns, _from, s) do
    case s.size_cache do
      {columns, _rows} -> {:reply, columns, s}
      nil -> {:reply, env_positive_int("COLUMNS") || 80, s}
    end
  end

  def handle_call(:terminal_rows, _from, s) do
    case s.size_cache do
      {_columns, rows} -> {:reply, rows, s}
      nil -> {:reply, env_positive_int("LINES") || 24, s}
    end
  end

  def handle_call(:terminal_kitty_protocol_active, _from, s) do
    {:reply, false, s}
  end

  def handle_call({:terminal_set_progress, true}, _from, s) do
    do_write(@progress_active_sequence)
    {:reply, :ok, %{s | progress_active: true}}
  end

  def handle_call({:terminal_set_progress, false}, _from, s) do
    do_write(@progress_clear_sequence)
    {:reply, :ok, %{s | progress_active: false}}
  end

  @impl true
  def handle_info({port, {:data, data}}, %State{port: port} = s) do
    buffer = StdinBuffer.process(s.buffer, data)
    flush_timer = reschedule_flush(s, buffer)
    {:noreply, %{s | buffer: buffer, flush_timer: flush_timer}}
  end

  def handle_info(:flush_check, s) do
    buffer = StdinBuffer.flush(s.buffer)
    {:noreply, %{s | buffer: buffer, flush_timer: nil}}
  end

  def handle_info(:keepalive, s) do
    if s.progress_active, do: do_write(@progress_active_sequence)
    keepalive_timer = Process.send_after(self(), :keepalive, 1000)
    {:noreply, %{s | keepalive_timer: keepalive_timer}}
  end

  def handle_info(:sigwinch, s) do
    size_cache = refresh_size(s)
    s = %{s | size_cache: size_cache}

    case s.on_resize do
      on_resize when is_function(on_resize) -> on_resize.()
      nil -> :ok
    end

    {:noreply, s}
  end

  def handle_info({:EXIT, _pid, _reason}, s) do
    if s.running do
      {:noreply, cleanup(s)}
    else
      {:noreply, s}
    end
  end

  defp terminal_input(s, data) do
    case s.on_input do
      on_input when is_function(on_input) -> on_input.(data)
      nil -> :ok
    end
  end

  defp do_write(data), do: IO.binwrite(:stdio, data)

  defp cleanup(s) do
    if s.progress_active, do: do_write(@progress_clear_sequence)

    if s.flush_timer, do: Process.cancel_timer(s.flush_timer)
    if s.keepalive_timer, do: Process.cancel_timer(s.keepalive_timer)

    if s.port && Port.info(s.port), do: Port.close(s.port)

    remove_winch_handler()
    restore_mode(s)
    restore_stdio_encoding(s)

    %{
      s
      | running: false,
        progress_active: false,
        port: nil,
        buffer: nil,
        flush_timer: nil,
        keepalive_timer: nil
    }
  end

  defp set_raw_stdio_encoding do
    case :io.getopts(:standard_io) do
      opts when is_list(opts) ->
        saved = Keyword.get(opts, :encoding, :unicode)
        :io.setopts(:standard_io, encoding: :latin1)
        saved

      _ ->
        nil
    end
  end

  defp restore_stdio_encoding(s) do
    case s.saved_encoding do
      nil ->
        :ok

      encoding ->
        :io.setopts(:standard_io, encoding: encoding)
        :ok
    end
  end

  defp reschedule_flush(s, buffer) do
    if s.flush_timer, do: Process.cancel_timer(s.flush_timer)

    if StdinBuffer.has_pending(buffer) do
      timeout =
        case StdinBuffer.pending(buffer) do
          :escape -> s.escape_timeout_ms
          _ -> StdinBuffer.default_sequence_timeout_ms()
        end

      Process.send_after(self(), :flush_check, timeout)
    else
      nil
    end
  end

  defp refresh_size(s) do
    case query_terminal_size(s) do
      {columns, rows} -> {columns, rows}
      nil -> s.size_cache
    end
  end

  defp query_terminal_size(s) do
    case String.split(String.trim(run_stty(s, ~c"size")), " ") do
      [rows, columns] ->
        case {Integer.parse(rows), Integer.parse(columns)} do
          {{r, ""}, {c, ""}} when r > 0 and c > 0 -> {c, r}
          _ -> nil
        end

      _ ->
        nil
    end
  end

  defp stty_save(s), do: String.trim(run_stty(s, ~c"-g"))

  defp stty_raw(s) do
    run_stty(s, ~c"raw -echo opost -ixoff")
    :ok
  end

  defp restore_mode(s) do
    case s.saved_stty do
      nil ->
        run_stty(s, ~c"sane")

      saved ->
        run_stty(s, to_charlist(saved))
    end

    :ok
  end

  defp run_stty(s, args) do
    case tty_device_path(s) do
      nil ->
        to_string(:os.cmd(~c"stty " ++ args ++ ~c" < /dev/tty"))

      path ->
        dev = stty_file_flag() ++ ~c" " ++ to_charlist(path) ++ ~c" "
        to_string(:os.cmd(~c"stty " ++ dev ++ args))
    end
  end

  defp tty_device_path(s) do
    case s.tty_path do
      :unresolved ->
        name =
          :os.cmd(~c"ps -o tty= -p " ++ :os.getpid())
          |> to_string()
          |> String.trim()

        if name == "" or name == "?" do
          nil
        else
          "/dev/" <> name
        end

      path ->
        path
    end
  end

  defp stty_file_flag do
    case :os.type() do
      {:unix, :darwin} -> ~c"-f"
      {:unix, _} -> ~c"-F"
    end
  end

  defp install_winch_handler(pid) do
    :os.set_signal(:sigwinch, :handle)

    :gen_event.add_handler(
      :erl_signal_server,
      AgentTui.Terminal.WinchHandler,
      pid
    )

    :ok
  end

  defp remove_winch_handler do
    :gen_event.swap_handler(
      :erl_signal_server,
      {AgentTui.Terminal.WinchHandler, :swap},
      {AgentTui.Terminal.DefaultWinchHandler, []}
    )

    :os.set_signal(:sigwinch, :default)
    :ok
  rescue
    _ ->
      :os.set_signal(:sigwinch, :default)
      :ok
  end

  defp env_positive_int(name) do
    case System.get_env(name) do
      nil ->
        nil

      value ->
        case Integer.parse(value) do
          {n, ""} when n > 0 -> n
          _ -> nil
        end
    end
  end

  def resolve_escape_timeout_ms do
    configured =
      case System.get_env("PI_TUI_ESC_TIMEOUT") do
        nil ->
          nil

        value ->
          case Integer.parse(value) do
            {n, ""} -> n
            _ -> nil
          end
      end

    cond do
      is_integer(configured) and configured > 0 ->
        configured

      System.get_env("SSH_CONNECTION") || System.get_env("SSH_TTY") ->
        @default_ssh_escape_timeout_ms

      true ->
        StdinBuffer.default_escape_timeout_ms()
    end
  end
end

defmodule AgentTui.Terminal.WinchHandler do
  def init(pid), do: {:ok, pid}

  def handle_event({:sigwinch, _}, pid) do
    send(pid, :sigwinch)
    {:ok, pid}
  end

  def handle_event(_event, pid), do: {:ok, pid}

  def handle_call(_msg, _from, pid), do: {:ok, :ok, pid}
end

defmodule AgentTui.Terminal.DefaultWinchHandler do
  def init(_args), do: {:ok, nil}

  def handle_event(_event, state), do: {:ok, state}

  def handle_call(_msg, _from, state), do: {:ok, :ok, state}
end
