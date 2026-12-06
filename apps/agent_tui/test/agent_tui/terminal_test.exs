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
    {:ok, vt} = VirtualTerminal.start_link(80, 24)
    assert Terminal.columns(vt) == 80
    assert Terminal.rows(vt) == 24
    refute Terminal.kitty_protocol_active(vt)
    Terminal.hide_cursor(vt)
    Terminal.show_cursor(vt)
    Terminal.move_by(vt, 2)
    Terminal.move_by(vt, -3)
    Terminal.clear_line(vt)
    Terminal.clear_from_cursor(vt)
    Terminal.clear_screen(vt)
    Terminal.set_progress(vt, true)
    Terminal.set_progress(vt, false)
    Terminal.set_title(vt, "x")
    Terminal.write(vt, "hi")

    assert VirtualTerminal.get_output(vt) ==
             "\e[?25l\e[?25h\e[2B\e[3A\e[K\e[J\e[2J\e[H\e]9;4;3\a\e]9;4;0\a\e]0;x\ahi"

    VirtualTerminal.clear_output(vt)
    assert VirtualTerminal.get_output(vt) == ""
  end

  test "virtual handlers" do
    {:ok, vt} = VirtualTerminal.start_link(80, 24)
    parent = self()

    VirtualTerminal.start(
      vt,
      fn s -> send(parent, {:input, s}) end,
      fn -> send(parent, :resize) end
    )

    VirtualTerminal.inject_input(vt, "k")
    VirtualTerminal.resize(vt, 100, 30)
    assert_received {:input, "k"}
    assert_received :resize
    assert VirtualTerminal.columns(vt) == 100
    assert VirtualTerminal.rows(vt) == 30
    VirtualTerminal.stop(vt)
    VirtualTerminal.inject_input(vt, "ignored")
    VirtualTerminal.resize(vt, 10, 10)
    refute_received {:input, "ignored"}
    refute_received :resize
  end

  test "process terminal create" do
    {:ok, t} = Terminal.start_link()
    refute Terminal.kitty_protocol_active(t)
    assert Terminal.columns(t) > 0
    assert Terminal.rows(t) > 0
  end
end
