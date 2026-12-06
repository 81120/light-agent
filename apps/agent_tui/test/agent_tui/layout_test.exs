defmodule AgentTui.LayoutTest do
  use ExUnit.Case, async: true

  alias AgentTui.{Env, Layout, ScrollView, Text, Theme, Tui, VirtualTerminal}

  defmodule CursorLines do
    def init(opts), do: %{lines: Keyword.fetch!(opts, :lines)}

    def render(state, _width, _env), do: {state.lines, state}
  end

  defp make_tui do
    {:ok, vt} = VirtualTerminal.start_link(80, 24)
    {:ok, tui} = Tui.start_link(vt)
    tui
  end

  defp layout_text(tui, s),
    do: Text.new(tui, text_value: s, padding_x: 0, padding_y: 0)

  defp render_frame(tui, tree, width, height) do
    env = Tui.make_env(Tui.state(tui))
    frame = Layout.render_layout_frame(tree, width, height, env)

    Enum.each(Env.take_updates(), fn {id, {_module, state}} ->
      GenServer.cast(tui, {:update_component, id, fn _ -> state end})
    end)

    frame
  end

  test "allocate" do
    sizes =
      Layout.allocate_stack_sizes(
        [Layout.default_opts(), Layout.opts(grow: 1)],
        [1, 1],
        5,
        0
      )

    assert Enum.at(sizes, 0) == 1
    assert Enum.at(sizes, 1) == 4

    sizes =
      Layout.allocate_stack_sizes(
        [Layout.default_opts(), Layout.default_opts()],
        [3, 3],
        4,
        0
      )

    assert Enum.at(sizes, 0) == 2
    assert Enum.at(sizes, 1) == 2

    sizes = Layout.allocate_stack_sizes([Layout.opts(basis: 3)], [99], nil, 0)
    assert Enum.at(sizes, 0) == 3

    sizes =
      Layout.allocate_stack_sizes(
        [Layout.opts(grow: 1, max_size: 2)],
        [1],
        10,
        0
      )

    assert Enum.at(sizes, 0) == 2
  end

  test "vstack" do
    tui = make_tui()

    tree =
      {:vstack, 0,
       [
         {{:leaf, layout_text(tui, "AAA")}, Layout.default_opts()},
         {{:leaf, layout_text(tui, "BBB")}, Layout.opts(grow: 1)}
       ]}

    frame = render_frame(tui, tree, 10, 5)
    assert length(frame.lines) == 5
    assert Enum.at(frame.lines, 0) == "AAA       "
    assert Enum.at(frame.lines, 1) == "BBB       "
    assert Enum.at(frame.lines, 2) == ""
    grow_box = Enum.at(frame.root.children, 1)
    assert grow_box.rect.height == 4
  end

  test "hstack" do
    tui = make_tui()

    tree =
      {:hstack, 1,
       [
         {{:leaf, layout_text(tui, "AAAA")}, Layout.opts(grow: 1)},
         {{:leaf, layout_text(tui, "BB")}, Layout.opts(basis: 2, shrink: 0)}
       ]}

    frame = render_frame(tui, tree, 10, 1)
    assert length(frame.lines) == 1
    [main, sidebar] = frame.root.children
    assert main.rect.x == 0
    assert main.rect.width == 7
    assert sidebar.rect.x == 8
    assert sidebar.rect.width == 2
    assert Enum.at(main.lines, 0) == "AAAA   "
    assert Enum.at(sidebar.lines, 0) == "BB"
    assert AgentTui.Utils.visible_width(Enum.at(frame.lines, 0)) == 10
  end

  test "hstack nested in vstack" do
    tui = make_tui()

    tree =
      {:vstack, 0,
       [
         {{:leaf, layout_text(tui, "TOP")}, Layout.default_opts()},
         {{:hstack, 1,
           [
             {{:leaf, layout_text(tui, "L")}, Layout.opts(grow: 1)},
             {{:leaf, layout_text(tui, "R")}, Layout.opts(basis: 3, shrink: 0)}
           ]}, Layout.opts(grow: 1)}
       ]}

    frame = render_frame(tui, tree, 8, 3)
    assert Enum.at(frame.lines, 0) == "TOP     "
    [_, hstack] = frame.root.children
    [_, right] = hstack.children
    assert right.rect.x == 5
    assert right.rect.width == 3
    assert hstack.rect.height == 2
  end

  test "visible entries" do
    tui = make_tui()
    Process.put(:hidden, true)

    tree =
      {:vstack, 0,
       [
         {{:leaf, layout_text(tui, "AAA")},
          Layout.opts(visible: fn _env -> not Process.get(:hidden) end)},
         {{:leaf, layout_text(tui, "BBB")}, Layout.default_opts()}
       ]}

    frame = render_frame(tui, tree, 10, 4)
    assert Enum.at(frame.lines, 0) == "BBB       "
    assert Enum.at(frame.lines, 1) == ""
    Process.put(:hidden, false)
    frame = render_frame(tui, tree, 10, 4)
    assert Enum.at(frame.lines, 0) == "AAA       "
    assert Enum.at(frame.lines, 1) == "BBB       "
  end

  test "scroll viewport" do
    tui = make_tui()
    content = Enum.map_join(0..9, "\n", &"l#{&1}")
    sv = ScrollView.new(tui)
    tree = {:scroll, {:leaf, layout_text(tui, content)}, sv}
    frame = render_frame(tui, tree, 10, 4)
    assert length(frame.lines) == 4
    assert Enum.at(frame.lines, 0) == "l6        "
    assert Enum.at(frame.lines, 3) == "l9        "
    assert ScrollView.scroll_top(sv) == 6
    ScrollView.scroll_to(sv, 0)
    frame = render_frame(tui, tree, 10, 4)
    assert Enum.at(frame.lines, 0) == "l0        "
    assert Enum.at(frame.lines, 3) == "l3        "
    assert frame.primary_scroll_view != nil
  end

  test "cursor line offset" do
    tui = make_tui()

    lines =
      Enum.map(0..5, fn i ->
        if i == 5, do: "cursor" <> Tui.cursor_marker(), else: "plain"
      end)

    component = Tui.register(tui, CursorLines, lines: lines)
    frame = render_frame(tui, {:leaf, component}, 10, 3)
    assert Enum.at(frame.lines, 2) == "cursor" <> Tui.cursor_marker()
    assert Enum.at(frame.lines, 1) == "plain"
  end

  test "background fill" do
    tui = make_tui()

    tree =
      {:vstack, 0,
       [
         {{:leaf, layout_text(tui, "AAA")},
          Layout.opts(basis: 2, bg: Theme.panel_alt_style())},
         {{:leaf, layout_text(tui, "BBB")}, Layout.default_opts()}
       ]}

    frame = render_frame(tui, tree, 10, 4)

    plain =
      Enum.map(frame.lines, &AgentTui.Utils.strip_terminal_sequences/1)

    assert Enum.at(plain, 0) == "AAA       "
    assert Enum.at(plain, 1) == "          "
    assert Enum.at(plain, 2) == "BBB       "
    assert Enum.at(plain, 3) == ""
    bg_code = Theme.bg_code(Theme.panel_alt_bg_color())
    assert String.contains?(Enum.at(frame.lines, 1), bg_code)

    refute Enum.any?(
             Enum.slice(frame.lines, 2, 2),
             &String.contains?(&1, bg_code)
           )
  end
end
