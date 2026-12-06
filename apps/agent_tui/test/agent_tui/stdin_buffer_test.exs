defmodule AgentTui.StdinBufferTest do
  use ExUnit.Case, async: true

  alias AgentTui.StdinBuffer

  defp make_collector do
    Process.put(:data, [])
    Process.put(:paste, [])

    StdinBuffer.create(
      fn s -> Process.put(:data, Process.get(:data) ++ [s]) end,
      fn s -> Process.put(:paste, Process.get(:paste) ++ [s]) end
    )
  end

  defp received, do: Process.get(:data)

  test "plain text" do
    t = make_collector()
    t = StdinBuffer.process(t, "hello")
    assert received() == ["h", "e", "l", "l", "o"]
    refute StdinBuffer.has_pending(t)
  end

  test "utf8 char" do
    t = make_collector()
    StdinBuffer.process(t, "éz")
    assert received() == ["é", "z"]
  end

  test "complete sequence" do
    t = make_collector()
    StdinBuffer.process(t, "\e[Ax")
    assert received() == ["\e[A", "x"]
  end

  test "incomplete sequence" do
    t = make_collector()
    t = StdinBuffer.process(t, "\e[")
    assert received() == []
    assert StdinBuffer.has_pending(t)
    assert StdinBuffer.pending(t) == :sequence
    assert StdinBuffer.get_buffer(t) == "\e["
    t = StdinBuffer.process(t, "1;5D")
    assert received() == ["\e[1;5D"]
    refute StdinBuffer.has_pending(t)
  end

  test "pending escape" do
    t = make_collector()
    t = StdinBuffer.process(t, "\e")
    assert received() == []
    assert StdinBuffer.is_pending_escape(t)
    assert StdinBuffer.pending(t) == :escape
    t = StdinBuffer.process(t, "[")
    assert received() == []
    t = StdinBuffer.flush(t)
    assert received() == ["\e["]
    refute StdinBuffer.has_pending(t)
  end

  test "flush raw csi" do
    t = make_collector()
    t = StdinBuffer.process(t, "\e[1")
    StdinBuffer.flush(t)
    assert received() == ["\e[1"]
  end

  test "flush control string split" do
    t = make_collector()
    t = StdinBuffer.process(t, "\e]1;")
    StdinBuffer.flush(t)
    assert received() == ["\e]", "1", ";"]
  end

  test "bracketed paste" do
    t = make_collector()
    t = StdinBuffer.process(t, "ab\e[200~pas")
    assert received() == ["a", "b"]
    t = StdinBuffer.process(t, "te\e[201~")
    assert Process.get(:paste) == ["paste"]
    assert received() == ["a", "b"]
    refute StdinBuffer.has_pending(t)
  end

  test "high byte meta" do
    t = make_collector()
    _t = StdinBuffer.process(t, "\xe1")
    assert received() == ["\ea"]
  end

  test "clear" do
    t = make_collector()
    t = StdinBuffer.process(t, "\e[")
    t = StdinBuffer.clear(t)
    refute StdinBuffer.has_pending(t)
    assert StdinBuffer.get_buffer(t) == ""
  end
end
