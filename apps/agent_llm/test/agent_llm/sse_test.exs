defmodule AgentLlm.SseTest do
  use ExUnit.Case, async: true

  alias AgentLlm.Sse

  test "buffers partial lines across chunk boundaries" do
    {lines, sse} = Sse.feed(Sse.new(), "data: hel")
    assert [] == lines

    {lines, sse} = Sse.feed(sse, "lo\n\ndata: ")
    assert ["data: hello", ""] == lines

    {lines, sse} = Sse.feed(sse, "done\n")
    assert ["data: done"] == lines
    assert "" == sse.remainder
  end
end
