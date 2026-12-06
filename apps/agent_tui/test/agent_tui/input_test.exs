defmodule AgentTui.InputTest do
  use ExUnit.Case, async: true

  alias AgentTui.{Input, Utils}

  test "typing" do
    i = Input.new()
    assert Input.get_value(i) == ""
    Input.handle_input(i, "a")
    Input.handle_input(i, "b")
    Input.handle_input(i, "c")
    assert Input.get_value(i) == "abc"
    Input.handle_input(i, "\x7f")
    assert Input.get_value(i) == "ab"
    Input.handle_input(i, "\e[D")
    Input.handle_input(i, "\e[D")
    Input.handle_input(i, "X")
    assert Input.get_value(i) == "Xab"
    Input.set_value(i, "hello")
    Input.handle_input(i, "\e[F")
    Input.handle_input(i, "Y")
    assert Input.get_value(i) == "helloY"
    submitted = AgentTui.Ref.new(nil)
    Input.set_on_submit(i, fn v -> AgentTui.Ref.put(submitted, v) end)
    Input.handle_input(i, "\r")
    assert AgentTui.Ref.get(submitted) == "helloY"
    escaped = AgentTui.Ref.new(false)
    Input.set_on_escape(i, fn -> AgentTui.Ref.put(escaped, true) end)
    Input.handle_input(i, "\e")
    assert AgentTui.Ref.get(escaped) == true
  end

  test "editing" do
    i = Input.new()
    Input.set_value(i, "hello world")
    Input.handle_input(i, "\e[F")
    Input.handle_input(i, "\x17")
    assert Input.get_value(i) == "hello "
    Input.handle_input(i, "\x15")
    assert Input.get_value(i) == ""
    Input.set_value(i, "hello world")
    Input.handle_input(i, "\x01")
    Input.handle_input(i, "\e[3~")
    assert Input.get_value(i) == "ello world"
    Input.handle_input(i, "\x0b")
    assert Input.get_value(i) == ""
  end

  test "movement" do
    i = Input.new()
    Input.set_value(i, "hello world")
    Input.handle_input(i, "\e[1;5C")
    Input.handle_input(i, "\x0b")
    assert Input.get_value(i) == "hello"
    j = Input.new()
    Input.set_value(j, "hello world")
    Input.handle_input(j, "\e[1;5C")
    Input.handle_input(j, "\e[1;5D")
    Input.handle_input(j, "\x0b")
    assert Input.get_value(j) == ""
  end

  test "paste" do
    i = Input.new()
    Input.handle_input(i, "\e[200~ab\ncd\e[201~")
    assert Input.get_value(i) == "ab    cd"
    Input.handle_input(i, "\e[200~x")
    Input.handle_input(i, "y\e[201~")
    assert Input.get_value(i) == "ab    cdxy"
  end

  test "render" do
    i = Input.new()
    Input.set_value(i, "hello")
    line = Enum.at(Input.render(i, 20), 0)
    assert String.starts_with?(line, "> ")
    assert String.contains?(line, "ello")
    assert String.contains?(line, "\e_pi:fc\a")
    assert Utils.visible_width(line) == 20
    long = Input.new()
    Input.set_value(long, String.duplicate("1234567890", 4))
    Input.handle_input(long, "\e[F")
    scrolled = Enum.at(Input.render(long, 20), 0)
    assert String.starts_with?(scrolled, "> 45678901234567890")
    assert Utils.visible_width(scrolled) == 20
  end

  test "placeholder" do
    i =
      Input.new(
        prompt: "> ",
        placeholder: "type here",
        placeholder_style: fn s -> s end
      )

    line = Enum.at(Input.render(i, 20), 0)
    assert String.contains?(line, "ype here")
    assert String.contains?(line, "\e_pi:fc\a")
    Input.handle_input(i, "h")
    refute String.contains?(Enum.at(Input.render(i, 20), 0), "ype here")
  end
end
