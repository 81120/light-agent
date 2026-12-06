defmodule AgentTui.Terminal do
  alias AgentTui.{Ref, StdinBuffer, Utils}

  defstruct [:mod, :ref]

  defmodule State do
    defstruct running: false,
              on_input: nil,
              on_resize: nil,
              saved_stty: nil,
              saved_encoding: nil,
              size_cache: nil,
              progress_active: false,
              escape_timeout_ms: 10,
              loop_pid: nil,
              tty_path: :unresolved
  end

  @default_ssh_escape_timeout_ms 100
  @progress_active_sequence "\e]9;4;3\a"
  @progress_clear_sequence "\e]9;4;0\a"

  def new do
    %__MODULE__{
      mod: __MODULE__,
      ref: Ref.new(%State{escape_timeout_ms: resolve_escape_timeout_ms()})
    }
  end

  def start(%__MODULE__{mod: mod} = t, on_input, on_resize)
      when mod != __MODULE__ do
    mod.start(t, on_input, on_resize)
  end

  def start(%__MODULE__{ref: ref} = t, on_input, on_resize) do
    parent = self()

    _pid =
      spawn_link(fn ->
        Process.flag(:trap_exit, true)
        saved = stty_save(ref)
        stty_raw(ref)
        saved_encoding = set_raw_stdio_encoding()

        port = Port.open({:fd, 0, 1}, [:binary, :in])

        install_winch_handler(self())
        refresh_size(ref)

        Ref.update(ref, fn s ->
          %{
            s
            | running: true,
              loop_pid: self(),
              on_input: on_input,
              on_resize: on_resize,
              saved_stty: saved,
              saved_encoding: saved_encoding
          }
        end)

        write(t, "\e[?2004h")
        send(parent, :terminal_ready)

        buffer =
          StdinBuffer.create(
            fn data -> terminal_input(ref, data) end,
            fn content ->
              terminal_input(ref, "\e[200~" <> content <> "\e[201~")
            end
          )

        Process.send_after(self(), :keepalive, 1000)
        loop(t, port, buffer, nil)
      end)

    receive do
      :terminal_ready -> :ok
    after
      5000 -> raise RuntimeError, "terminal failed to start"
    end
  end

  def stop(%__MODULE__{mod: mod} = t) when mod != __MODULE__ do
    mod.stop(t)
  end

  def stop(%__MODULE__{ref: ref} = t) do
    if Ref.get(ref).progress_active do
      write(t, @progress_clear_sequence)
    end

    Ref.update(ref, fn s -> %{s | progress_active: false} end)

    case Ref.get(ref).loop_pid do
      nil ->
        write(t, "\e[?2004l")

        Ref.update(ref, fn s ->
          %{s | on_input: nil, on_resize: nil, running: false}
        end)

        :ok

      pid ->
        send(pid, {:stop_terminal, self()})

        receive do
          :terminal_stopped -> :ok
        after
          3000 -> :ok
        end
    end
  end

  def write(%__MODULE__{mod: mod} = t, data) when mod != __MODULE__ do
    mod.write(t, data)
  end

  def write(%__MODULE__{}, data) do
    IO.binwrite(:stdio, data)
  end

  def columns(%__MODULE__{mod: mod} = t) when mod != __MODULE__ do
    mod.columns(t)
  end

  def columns(%__MODULE__{ref: ref}) do
    case Ref.get(ref).size_cache do
      {columns, _rows} -> columns
      nil -> env_positive_int("COLUMNS") || 80
    end
  end

  def rows(%__MODULE__{mod: mod} = t) when mod != __MODULE__ do
    mod.rows(t)
  end

  def rows(%__MODULE__{ref: ref}) do
    case Ref.get(ref).size_cache do
      {_columns, rows} -> rows
      nil -> env_positive_int("LINES") || 24
    end
  end

  def kitty_protocol_active(%__MODULE__{mod: mod} = t) when mod != __MODULE__ do
    mod.kitty_protocol_active(t)
  end

  def kitty_protocol_active(%__MODULE__{}), do: false

  def move_by(%__MODULE__{mod: mod} = t, lines) when mod != __MODULE__ do
    mod.move_by(t, lines)
  end

  def move_by(t, lines) when lines > 0, do: write(t, "\e[#{lines}B")
  def move_by(t, lines) when lines < 0, do: write(t, "\e[#{-lines}A")
  def move_by(_t, 0), do: :ok

  def hide_cursor(%__MODULE__{mod: mod} = t) when mod != __MODULE__ do
    mod.hide_cursor(t)
  end

  def hide_cursor(t), do: write(t, "\e[?25l")

  def show_cursor(%__MODULE__{mod: mod} = t) when mod != __MODULE__ do
    mod.show_cursor(t)
  end

  def show_cursor(t), do: write(t, "\e[?25h")

  def clear_line(%__MODULE__{mod: mod} = t) when mod != __MODULE__ do
    mod.clear_line(t)
  end

  def clear_line(t), do: write(t, "\e[K")

  def clear_from_cursor(%__MODULE__{mod: mod} = t) when mod != __MODULE__ do
    mod.clear_from_cursor(t)
  end

  def clear_from_cursor(t), do: write(t, "\e[J")

  def clear_screen(%__MODULE__{mod: mod} = t) when mod != __MODULE__ do
    mod.clear_screen(t)
  end

  def clear_screen(t), do: write(t, "\e[2J\e[H")

  def set_title(%__MODULE__{mod: mod} = t, title) when mod != __MODULE__ do
    mod.set_title(t, title)
  end

  def set_title(t, title) do
    write(t, "\e]0;" <> Utils.replace_control_characters(title) <> "\a")
  end

  def set_progress(%__MODULE__{mod: mod} = t, active) when mod != __MODULE__ do
    mod.set_progress(t, active)
  end

  def set_progress(%__MODULE__{ref: ref} = t, true) do
    Ref.update(ref, fn s -> %{s | progress_active: true} end)
    write(t, @progress_active_sequence)
  end

  def set_progress(%__MODULE__{ref: ref} = t, false) do
    Ref.update(ref, fn s -> %{s | progress_active: false} end)
    write(t, @progress_clear_sequence)
  end

  defp terminal_input(ref, data) do
    case Ref.get(ref).on_input do
      on_input when is_function(on_input) -> on_input.(data)
      nil -> :ok
    end
  end

  defp loop(%__MODULE__{ref: ref} = t, port, buffer, flush_timer) do
    receive do
      {^port, {:data, data}} ->
        buffer = StdinBuffer.process(buffer, data)
        flush_timer = reschedule_flush(ref, buffer, flush_timer)
        loop(t, port, buffer, flush_timer)

      :flush_check ->
        buffer = StdinBuffer.flush(buffer)
        loop(t, port, buffer, nil)

      :keepalive ->
        if Ref.get(ref).progress_active, do: write(t, @progress_active_sequence)
        Process.send_after(self(), :keepalive, 1000)
        loop(t, port, buffer, flush_timer)

      :sigwinch ->
        refresh_size(ref)

        case Ref.get(ref).on_resize do
          on_resize when is_function(on_resize) -> on_resize.()
          nil -> :ok
        end

        loop(t, port, buffer, flush_timer)

      {:stop_terminal, from} ->
        cleanup_terminal(t, port, flush_timer)
        send(from, :terminal_stopped)
        :ok

      {:EXIT, _pid, _reason} ->
        cleanup_terminal(t, port, flush_timer)
        :ok
    end
  end

  defp cleanup_terminal(%__MODULE__{ref: ref} = t, port, flush_timer) do
    write(t, "\e[?2004l")

    if flush_timer, do: Process.cancel_timer(flush_timer)

    if port && Port.info(port), do: Port.close(port)

    remove_winch_handler()
    restore_mode(ref)
    restore_stdio_encoding(ref)

    Ref.update(ref, fn s ->
      %{s | running: false, on_input: nil, on_resize: nil, loop_pid: nil}
    end)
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

  defp restore_stdio_encoding(ref) do
    case Ref.get(ref).saved_encoding do
      nil ->
        :ok

      encoding ->
        :io.setopts(:standard_io, encoding: encoding)
        :ok
    end
  end

  defp reschedule_flush(ref, buffer, flush_timer) do
    if flush_timer, do: Process.cancel_timer(flush_timer)

    if StdinBuffer.has_pending(buffer) do
      timeout =
        case StdinBuffer.pending(buffer) do
          :escape -> Ref.get(ref).escape_timeout_ms
          _ -> StdinBuffer.default_sequence_timeout_ms()
        end

      Process.send_after(self(), :flush_check, timeout)
    else
      nil
    end
  end

  defp refresh_size(ref) do
    case query_terminal_size(ref) do
      {columns, rows} ->
        Ref.update(ref, fn s -> %{s | size_cache: {columns, rows}} end)

      nil ->
        :ok
    end
  end

  defp query_terminal_size(ref) do
    case String.split(String.trim(run_stty(ref, ~c"size")), " ") do
      [rows, columns] ->
        case {Integer.parse(rows), Integer.parse(columns)} do
          {{r, ""}, {c, ""}} when r > 0 and c > 0 -> {c, r}
          _ -> nil
        end

      _ ->
        nil
    end
  end

  defp stty_save(ref), do: String.trim(run_stty(ref, ~c"-g"))

  defp stty_raw(ref) do
    run_stty(ref, ~c"raw -echo opost -ixoff")
    :ok
  end

  defp restore_mode(ref) do
    case Ref.get(ref).saved_stty do
      nil ->
        run_stty(ref, ~c"sane")

      saved ->
        run_stty(ref, to_charlist(saved))
    end

    :ok
  end

  defp run_stty(ref, args) do
    case tty_device_path(ref) do
      nil ->
        to_string(:os.cmd(~c"stty " ++ args ++ ~c" < /dev/tty"))

      path ->
        dev = stty_file_flag() ++ ~c" " ++ to_charlist(path) ++ ~c" "
        to_string(:os.cmd(~c"stty " ++ dev ++ args))
    end
  end

  defp tty_device_path(ref) do
    case Ref.get(ref).tty_path do
      :unresolved ->
        name =
          :os.cmd(~c"ps -o tty= -p " ++ :os.getpid())
          |> to_string()
          |> String.trim()

        path = if name == "" or name == "?", do: nil, else: "/dev/" <> name
        Ref.update(ref, fn s -> %{s | tty_path: path} end)
        path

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
