defmodule AgentTui.LayoutTest do
  use ExUnit.Case, async: true

  alias AgentTui.{Component, Layout, ScrollView, Text, Theme, Tui, Utils}

  defmodule CursorLines do
    def new(lines), do: Component.new(__MODULE__, %{lines: lines})

    def render(component, _width), do: Component.state(component).lines
  end

  defp layout_text(s), do: Text.new(text_value: s, padding_x: 0, padding_y: 0)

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
    tree =
      {:vstack, 0,
       [
         {{:leaf, layout_text("AAA")}, Layout.default_opts()},
         {{:leaf, layout_text("BBB")}, Layout.opts(grow: 1)}
       ]}

    frame = Layout.render_layout_frame(tree, 10, 5)
    assert length(frame.f_lines) == 5
    assert Enum.at(frame.f_lines, 0) == "AAA       "
    assert Enum.at(frame.f_lines, 1) == "BBB       "
    assert Enum.at(frame.f_lines, 2) == ""
    grow_box = Enum.at(frame.f_root.b_children, 1)
    assert grow_box.b_rect.height == 4
  end

  test "hstack" do
    tree =
      {:hstack, 1,
       [
         {{:leaf, layout_text("AAAA")}, Layout.opts(grow: 1)},
         {{:leaf, layout_text("BB")}, Layout.opts(basis: 2, shrink: 0)}
       ]}

    frame = Layout.render_layout_frame(tree, 10, 1)
    assert length(frame.f_lines) == 1
    [main, sidebar] = frame.f_root.b_children
    assert main.b_rect.x == 0
    assert main.b_rect.width == 7
    assert sidebar.b_rect.x == 8
    assert sidebar.b_rect.width == 2
    assert Enum.at(main.b_lines, 0) == "AAAA   "
    assert Enum.at(sidebar.b_lines, 0) == "BB"
    assert Utils.visible_width(Enum.at(frame.f_lines, 0)) == 10
  end

  test "hstack nested in vstack" do
    tree =
      {:vstack, 0,
       [
         {{:leaf, layout_text("TOP")}, Layout.default_opts()},
         {{:hstack, 1,
           [
             {{:leaf, layout_text("L")}, Layout.opts(grow: 1)},
             {{:leaf, layout_text("R")}, Layout.opts(basis: 3, shrink: 0)}
           ]}, Layout.opts(grow: 1)}
       ]}

    frame = Layout.render_layout_frame(tree, 8, 3)
    assert Enum.at(frame.f_lines, 0) == "TOP     "
    [_, hstack] = frame.f_root.b_children
    [_, right] = hstack.b_children
    assert right.b_rect.x == 5
    assert right.b_rect.width == 3
    assert hstack.b_rect.height == 2
  end

  test "visible entries" do
    hidden = AgentTui.Ref.new(true)

    tree =
      {:vstack, 0,
       [
         {{:leaf, layout_text("AAA")},
          Layout.opts(visible: fn -> !AgentTui.Ref.get(hidden) end)},
         {{:leaf, layout_text("BBB")}, Layout.default_opts()}
       ]}

    frame = Layout.render_layout_frame(tree, 10, 4)
    assert Enum.at(frame.f_lines, 0) == "BBB       "
    assert Enum.at(frame.f_lines, 1) == ""
    AgentTui.Ref.put(hidden, false)
    frame = Layout.render_layout_frame(tree, 10, 4)
    assert Enum.at(frame.f_lines, 0) == "AAA       "
    assert Enum.at(frame.f_lines, 1) == "BBB       "
  end

  test "scroll viewport" do
    content = Enum.map_join(0..9, "\n", &"l#{&1}")
    sv = ScrollView.new()
    tree = {:scroll, {:leaf, layout_text(content)}, sv}
    frame = Layout.render_layout_frame(tree, 10, 4)
    assert length(frame.f_lines) == 4
    assert Enum.at(frame.f_lines, 0) == "l6        "
    assert Enum.at(frame.f_lines, 3) == "l9        "
    assert ScrollView.scroll_top(sv) == 6
    ScrollView.scroll_to(sv, 0)
    frame = Layout.render_layout_frame(tree, 10, 4)
    assert Enum.at(frame.f_lines, 0) == "l0        "
    assert Enum.at(frame.f_lines, 3) == "l3        "
    assert frame.f_primary_scroll_view != nil
  end

  test "cursor line offset" do
    lines =
      Enum.map(0..5, fn i ->
        if i == 5, do: "cursor" <> Tui.cursor_marker(), else: "plain"
      end)

    component = CursorLines.new(lines)
    frame = Layout.render_layout_frame({:leaf, component}, 10, 3)
    assert Enum.at(frame.f_lines, 2) == "cursor" <> Tui.cursor_marker()
    assert Enum.at(frame.f_lines, 1) == "plain"
  end

  test "background fill" do
    tree =
      {:vstack, 0,
       [
         {{:leaf, layout_text("AAA")},
          Layout.opts(basis: 2, bg: Theme.panel_alt_style())},
         {{:leaf, layout_text("BBB")}, Layout.default_opts()}
       ]}

    frame = Layout.render_layout_frame(tree, 10, 4)
    plain = Enum.map(frame.f_lines, &Utils.strip_terminal_sequences/1)
    assert Enum.at(plain, 0) == "AAA       "
    assert Enum.at(plain, 1) == "          "
    assert Enum.at(plain, 2) == "BBB       "
    assert Enum.at(plain, 3) == ""
    bg_code = Theme.bg_code(Theme.panel_alt_bg_color())
    assert String.contains?(Enum.at(frame.f_lines, 1), bg_code)

    refute Enum.any?(
             Enum.slice(frame.f_lines, 2, 2),
             &String.contains?(&1, bg_code)
           )
  end
end
