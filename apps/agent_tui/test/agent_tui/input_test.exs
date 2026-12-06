defmodule AgentTui.InputTest do
  use ExUnit.Case, async: true

  alias AgentTui.{Component, Input, Tui, Utils, VirtualTerminal}

  defp make_tui do
    {:ok, vt} = VirtualTerminal.start_link(80, 24)
    {:ok, tui} = Tui.start_link(vt)
    tui
  end

  test "typing" do
    tui = make_tui()
    i = Input.new(tui)
    assert Input.get_value(i) == ""
    Component.handle_input(i, "a")
    Component.handle_input(i, "b")
    Component.handle_input(i, "c")
    assert Input.get_value(i) == "abc"
    Component.handle_input(i, "\x7f")
    assert Input.get_value(i) == "ab"
    Component.handle_input(i, "\e[D")
    Component.handle_input(i, "\e[D")
    Component.handle_input(i, "X")
    assert Input.get_value(i) == "Xab"
    Input.set_value(i, "hello")
    Component.handle_input(i, "\e[F")
    Component.handle_input(i, "Y")
    assert Input.get_value(i) == "helloY"
    parent = self()
    Input.set_on_submit(i, fn v -> send(parent, {:submitted, v}) end)
    Component.handle_input(i, "\r")
    assert_received {:submitted, "helloY"}
    Input.set_on_escape(i, fn -> send(parent, :escaped) end)
    Component.handle_input(i, "\e")
    assert_received :escaped
  end

  test "editing" do
    tui = make_tui()
    i = Input.new(tui)
    Input.set_value(i, "hello world")
    Component.handle_input(i, "\e[F")
    Component.handle_input(i, "\x17")
    assert Input.get_value(i) == "hello "
    Component.handle_input(i, "\x15")
    assert Input.get_value(i) == ""
    Input.set_value(i, "hello world")
    Component.handle_input(i, "\x01")
    Component.handle_input(i, "\e[3~")
    assert Input.get_value(i) == "ello world"
    Component.handle_input(i, "\x0b")
    assert Input.get_value(i) == ""
  end

  test "movement" do
    tui = make_tui()
    i = Input.new(tui)
    Input.set_value(i, "hello world")
    Component.handle_input(i, "\e[1;5C")
    Component.handle_input(i, "\x0b")
    assert Input.get_value(i) == "hello"
    j = Input.new(tui)
    Input.set_value(j, "hello world")
    Component.handle_input(j, "\e[1;5C")
    Component.handle_input(j, "\e[1;5D")
    Component.handle_input(j, "\x0b")
    assert Input.get_value(j) == ""
  end

  test "paste" do
    tui = make_tui()
    i = Input.new(tui)
    Component.handle_input(i, "\e[200~ab\ncd\e[201~")
    assert Input.get_value(i) == "ab    cd"
    Component.handle_input(i, "\e[200~x")
    Component.handle_input(i, "y\e[201~")
    assert Input.get_value(i) == "ab    cdxy"
  end

  test "render" do
    tui = make_tui()
    i = Input.new(tui)
    Input.set_value(i, "hello")
    line = Enum.at(Component.render(i, 20), 0)
    assert String.starts_with?(line, "> ")
    assert String.contains?(line, "ello")
    assert String.contains?(line, "\e_pi:fc\a")
    assert Utils.visible_width(line) == 20
    long = Input.new(tui)
    Input.set_value(long, String.duplicate("1234567890", 4))
    Component.handle_input(long, "\e[F")
    scrolled = Enum.at(Component.render(long, 20), 0)
    assert String.starts_with?(scrolled, "> 45678901234567890")
    assert Utils.visible_width(scrolled) == 20
  end

  test "placeholder" do
    tui = make_tui()

    i =
      Input.new(tui,
        prompt: "> ",
        placeholder: "type here",
        placeholder_style: fn s -> s end
      )

    line = Enum.at(Component.render(i, 20), 0)
    assert String.contains?(line, "ype here")
    assert String.contains?(line, "\e_pi:fc\a")
    Component.handle_input(i, "h")
    refute String.contains?(Enum.at(Component.render(i, 20), 0), "ype here")
  end
end
