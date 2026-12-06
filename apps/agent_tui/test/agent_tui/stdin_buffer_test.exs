defmodule AgentTui.StdinBufferTest do
  use ExUnit.Case, async: true

  alias AgentTui.StdinBuffer

  defp make_collector do
    data = AgentTui.Ref.new([])
    paste = AgentTui.Ref.new([])

    t =
      StdinBuffer.create(
        fn s -> AgentTui.Ref.update(data, &[s | &1]) end,
        fn s -> AgentTui.Ref.update(paste, &[s | &1]) end
      )

    {data, paste, t}
  end

  defp received(data), do: Enum.reverse(AgentTui.Ref.get(data))

  test "plain text" do
    {data, _paste, t} = make_collector()
    t = StdinBuffer.process(t, "hello")
    assert received(data) == ["h", "e", "l", "l", "o"]
    refute StdinBuffer.has_pending(t)
  end

  test "utf8 char" do
    {data, _paste, t} = make_collector()
    StdinBuffer.process(t, "éz")
    assert received(data) == ["é", "z"]
  end

  test "complete sequence" do
    {data, _paste, t} = make_collector()
    StdinBuffer.process(t, "\e[Ax")
    assert received(data) == ["\e[A", "x"]
  end

  test "incomplete sequence" do
    {data, _paste, t} = make_collector()
    t = StdinBuffer.process(t, "\e[")
    assert received(data) == []
    assert StdinBuffer.has_pending(t)
    assert StdinBuffer.pending(t) == :sequence
    assert StdinBuffer.get_buffer(t) == "\e["
    t = StdinBuffer.process(t, "1;5D")
    assert received(data) == ["\e[1;5D"]
    refute StdinBuffer.has_pending(t)
  end

  test "pending escape" do
    {data, _paste, t} = make_collector()
    t = StdinBuffer.process(t, "\e")
    assert received(data) == []
    assert StdinBuffer.is_pending_escape(t)
    assert StdinBuffer.pending(t) == :escape
    t = StdinBuffer.process(t, "[")
    assert received(data) == []
    t = StdinBuffer.flush(t)
    assert received(data) == ["\e["]
    refute StdinBuffer.has_pending(t)
  end

  test "flush raw csi" do
    {data, _paste, t} = make_collector()
    t = StdinBuffer.process(t, "\e[1")
    StdinBuffer.flush(t)
    assert received(data) == ["\e[1"]
  end

  test "flush control string split" do
    {data, _paste, t} = make_collector()
    t = StdinBuffer.process(t, "\e]1;")
    StdinBuffer.flush(t)
    assert received(data) == ["\e]", "1", ";"]
  end

  test "bracketed paste" do
    {data, paste, t} = make_collector()
    t = StdinBuffer.process(t, "ab\e[200~pas")
    assert received(data) == ["a", "b"]
    t = StdinBuffer.process(t, "te\e[201~")
    assert Enum.reverse(AgentTui.Ref.get(paste)) == ["paste"]
    assert received(data) == ["a", "b"]
    refute StdinBuffer.has_pending(t)
  end

  test "high byte meta" do
    {data, _paste, t} = make_collector()
    _t = StdinBuffer.process(t, "\xe1")
    assert received(data) == ["\ea"]
  end

  test "clear" do
    {_data, _paste, t} = make_collector()
    t = StdinBuffer.process(t, "\e[")
    t = StdinBuffer.clear(t)
    refute StdinBuffer.has_pending(t)
    assert StdinBuffer.get_buffer(t) == ""
  end
end
