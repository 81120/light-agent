defmodule AgentTui.TerminalTest do
  use ExUnit.Case, async: false

  alias AgentTui.{StdinBuffer, Terminal, VirtualTerminal}

  test "escape timeout override" do
    System.put_env("PI_TUI_ESC_TIMEOUT", "250")
    assert Terminal.resolve_escape_timeout_ms() == 250
    System.put_env("PI_TUI_ESC_TIMEOUT", "0")
    fallback = Terminal.resolve_escape_timeout_ms()

    assert fallback == StdinBuffer.default_escape_timeout_ms() or
             fallback == 100

    System.put_env("PI_TUI_ESC_TIMEOUT", "abc")
    assert Terminal.resolve_escape_timeout_ms() == fallback
  after
    System.delete_env("PI_TUI_ESC_TIMEOUT")
  end

  test "virtual output" do
    t = VirtualTerminal.new(80, 24)
    assert VirtualTerminal.columns(t) == 80
    assert VirtualTerminal.rows(t) == 24
    refute VirtualTerminal.kitty_protocol_active(t)
    VirtualTerminal.hide_cursor(t)
    VirtualTerminal.show_cursor(t)
    VirtualTerminal.move_by(t, 2)
    VirtualTerminal.move_by(t, -3)
    VirtualTerminal.clear_line(t)
    VirtualTerminal.clear_from_cursor(t)
    VirtualTerminal.clear_screen(t)
    VirtualTerminal.set_progress(t, true)
    VirtualTerminal.set_progress(t, false)
    VirtualTerminal.set_title(t, "x")
    VirtualTerminal.write(t, "hi")

    assert VirtualTerminal.get_output(t) ==
             "\e[?25l\e[?25h\e[2B\e[3A\e[K\e[J\e[2J\e[H\e]9;4;3\a\e]9;4;0\a\e]0;x\ahi"

    VirtualTerminal.clear_output(t)
    assert VirtualTerminal.get_output(t) == ""
  end

  test "virtual handlers" do
    t = VirtualTerminal.new(80, 24)
    inputs = AgentTui.Ref.new([])
    resizes = AgentTui.Ref.new(0)

    VirtualTerminal.start(
      t,
      fn s -> AgentTui.Ref.update(inputs, &[s | &1]) end,
      fn -> AgentTui.Ref.update(resizes, &(&1 + 1)) end
    )

    VirtualTerminal.inject_input(t, "k")
    VirtualTerminal.resize(t, 100, 30)
    assert Enum.reverse(AgentTui.Ref.get(inputs)) == ["k"]
    assert AgentTui.Ref.get(resizes) == 1
    assert VirtualTerminal.columns(t) == 100
    assert VirtualTerminal.rows(t) == 30
    VirtualTerminal.stop(t)
    VirtualTerminal.inject_input(t, "ignored")
    VirtualTerminal.resize(t, 10, 10)
    assert Enum.reverse(AgentTui.Ref.get(inputs)) == ["k"]
    assert AgentTui.Ref.get(resizes) == 1
  end

  test "process terminal create" do
    t = Terminal.new()
    refute Terminal.kitty_protocol_active(t)
    assert Terminal.columns(t) > 0
    assert Terminal.rows(t) > 0
  end
end
