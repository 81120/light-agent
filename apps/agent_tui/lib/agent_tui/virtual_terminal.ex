defmodule AgentTui.VirtualTerminal do
  alias AgentTui.{Ref, Terminal, Utils}

  defstruct columns: 80,
            rows: 24,
            on_input: nil,
            on_resize: nil,
            output: []

  def new(width, height) do
    %Terminal{
      mod: __MODULE__,
      ref: Ref.new(%__MODULE__{columns: width, rows: height})
    }
  end

  def start(%Terminal{ref: ref}, on_input, on_resize) do
    Ref.update(ref, fn s -> %{s | on_input: on_input, on_resize: on_resize} end)
  end

  def stop(%Terminal{ref: ref}) do
    Ref.update(ref, fn s -> %{s | on_input: nil, on_resize: nil} end)
  end

  def write(%Terminal{ref: ref}, data) do
    Ref.update(ref, fn s -> %{s | output: [data | s.output]} end)
  end

  def columns(%Terminal{ref: ref}), do: Ref.get(ref).columns
  def rows(%Terminal{ref: ref}), do: Ref.get(ref).rows
  def kitty_protocol_active(%Terminal{}), do: false

  def move_by(t, lines) when lines > 0, do: write(t, "\e[#{lines}B")
  def move_by(t, lines) when lines < 0, do: write(t, "\e[#{-lines}A")
  def move_by(_t, 0), do: :ok

  def hide_cursor(t), do: write(t, "\e[?25l")
  def show_cursor(t), do: write(t, "\e[?25h")
  def clear_line(t), do: write(t, "\e[K")
  def clear_from_cursor(t), do: write(t, "\e[J")
  def clear_screen(t), do: write(t, "\e[2J\e[H")

  def set_title(t, title) do
    write(t, "\e]0;" <> Utils.replace_control_characters(title) <> "\a")
  end

  def set_progress(t, true), do: write(t, "\e]9;4;3\a")
  def set_progress(t, false), do: write(t, "\e]9;4;0\a")

  def inject_input(%Terminal{ref: ref}, data) do
    case Ref.get(ref).on_input do
      on_input when is_function(on_input) -> on_input.(data)
      nil -> :ok
    end
  end

  def resize(%Terminal{ref: ref}, width, height) do
    Ref.update(ref, fn s -> %{s | columns: width, rows: height} end)

    case Ref.get(ref).on_resize do
      on_resize when is_function(on_resize) -> on_resize.()
      nil -> :ok
    end
  end

  def get_output(%Terminal{ref: ref}) do
    ref
    |> Ref.get()
    |> Map.fetch!(:output)
    |> Enum.reverse()
    |> IO.iodata_to_binary()
  end

  def clear_output(%Terminal{ref: ref}) do
    Ref.update(ref, fn s -> %{s | output: []} end)
  end
end
