defmodule AgentTui.VirtualTerminal do
  use GenServer

  defstruct columns: 80,
            rows: 24,
            on_input: nil,
            on_resize: nil,
            output: []

  def start_link(width \\ 80, height \\ 24) do
    GenServer.start_link(__MODULE__, {width, height})
  end

  def start(vt, on_input, on_resize),
    do: GenServer.call(vt, {:terminal_start, on_input, on_resize})

  def stop(vt), do: GenServer.call(vt, :terminal_stop)

  def write(vt, data), do: GenServer.call(vt, {:terminal_write, data})

  def columns(vt), do: GenServer.call(vt, :terminal_columns)

  def rows(vt), do: GenServer.call(vt, :terminal_rows)

  def kitty_protocol_active(vt),
    do: GenServer.call(vt, :terminal_kitty_protocol_active)

  def set_progress(vt, active),
    do: GenServer.call(vt, {:terminal_set_progress, active})

  def inject_input(vt, data), do: GenServer.call(vt, {:inject_input, data})

  def resize(vt, width, height),
    do: GenServer.call(vt, {:resize, width, height})

  def get_output(vt), do: GenServer.call(vt, :get_output)

  def clear_output(vt), do: GenServer.call(vt, :clear_output)

  @impl true
  def init({width, height}) do
    {:ok, %__MODULE__{columns: width, rows: height}}
  end

  @impl true
  def handle_call({:terminal_start, on_input, on_resize}, _from, s) do
    {:reply, :ok, %{s | on_input: on_input, on_resize: on_resize}}
  end

  def handle_call(:terminal_stop, _from, s) do
    {:reply, :ok, %{s | on_input: nil, on_resize: nil}}
  end

  def handle_call({:terminal_write, data}, _from, s) do
    {:reply, :ok, %{s | output: [data | s.output]}}
  end

  def handle_call(:terminal_columns, _from, s), do: {:reply, s.columns, s}

  def handle_call(:terminal_rows, _from, s), do: {:reply, s.rows, s}

  def handle_call(:terminal_kitty_protocol_active, _from, s) do
    {:reply, false, s}
  end

  def handle_call({:terminal_set_progress, active}, _from, s) do
    data = if active, do: "\e]9;4;3\a", else: "\e]9;4;0\a"
    {:reply, :ok, %{s | output: [data | s.output]}}
  end

  def handle_call({:inject_input, data}, _from, s) do
    case s.on_input do
      on_input when is_function(on_input) -> on_input.(data)
      nil -> :ok
    end

    {:reply, :ok, s}
  end

  def handle_call({:resize, width, height}, _from, s) do
    s = %{s | columns: width, rows: height}

    case s.on_resize do
      on_resize when is_function(on_resize) -> on_resize.()
      nil -> :ok
    end

    {:reply, :ok, s}
  end

  def handle_call(:get_output, _from, s) do
    {:reply, s.output |> Enum.reverse() |> IO.iodata_to_binary(), s}
  end

  def handle_call(:clear_output, _from, s) do
    {:reply, :ok, %{s | output: []}}
  end
end
