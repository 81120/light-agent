defmodule AgentTui.SidebarTest do
  use ExUnit.Case, async: true

  alias AgentTui.{Sidebar, Utils}

  test "formatting" do
    assert Sidebar.format_tokens(999) == "999"
    assert Sidebar.format_tokens(12_345) == "12.3K"
    assert Sidebar.format_tokens(1_500_000) == "1.5M"
    assert Sidebar.percent_used(32_000, 128_000) == 25
    assert Sidebar.percent_used(32_000, 0) == 0
    assert Sidebar.format_cost(0.05) == "$0.05"
  end

  test "render" do
    data = %Sidebar.SidebarData{
      sd_title: "Build a table",
      sd_context_tokens: 32_000,
      sd_context_window: 128_000,
      sd_cost_usd: 0.05,
      sd_tools: ["read_file", "bash"],
      sd_session: "1m 03s",
      sd_workspace: "~/code/ocaml/pi",
      sd_version: "0.1.0"
    }

    sidebar = Sidebar.new(fn -> data end, padding_y: 0)

    plain =
      Sidebar.render(sidebar, 34) |> Enum.map(&Utils.strip_terminal_sequences/1)

    has = fn text ->
      Enum.any?(plain, fn line -> String.trim(line) == text end)
    end

    assert has.("Build a table")
    assert has.("Context")
    assert has.("32.0K tokens")
    assert has.("25% used")
    assert has.("$0.05 spent")
    assert has.("1m 03s")
    assert has.("● read_file")
    assert has.("~/code/ocaml/pi")
    assert has.("● baymax 0.1.0")

    assert Enum.all?(plain, fn line -> Utils.visible_width(line) == 34 end)
  end
end
