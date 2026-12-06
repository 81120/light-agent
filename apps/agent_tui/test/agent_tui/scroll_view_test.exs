defmodule AgentTui.ScrollViewTest do
  use ExUnit.Case, async: true

  alias AgentTui.{ScrollView, Tui, VirtualTerminal}

  defp make_tui do
    {:ok, vt} = VirtualTerminal.start_link(80, 24)
    {:ok, tui} = Tui.start_link(vt)
    tui
  end

  test "pure state transitions" do
    state = ScrollView.update_layout_state(ScrollView.init(), 30, 10)
    assert state.scroll_top == 20
    assert state.following_end

    {state, moved} = ScrollView.scroll_by_state(state, -30)
    assert state.scroll_top == 0
    assert moved == -20
    refute state.following_end

    state = ScrollView.update_layout_state(state, 50, 10)
    assert state.scroll_top == 0

    state = ScrollView.scroll_to_state(state, 5)
    assert state.scroll_top == 5

    state = ScrollView.update_layout_state(state, 60, 10)
    assert state.scroll_top == 5

    state = ScrollView.scroll_to_end_state(state)
    assert state.scroll_top == 50
    assert state.following_end

    state = ScrollView.scroll_to_start_state(state)
    assert state.scroll_top == 0
    refute state.following_end
  end

  test "follow end" do
    tui = make_tui()
    sv = ScrollView.new(tui)
    ScrollView.update_layout(sv, 30, 10)
    assert ScrollView.scroll_top(sv) == 20
    assert ScrollView.is_following_end(sv) == true
    ScrollView.update_layout(sv, 40, 10)
    assert ScrollView.scroll_top(sv) == 30
    ScrollView.scroll_to(sv, 5)
    assert ScrollView.scroll_top(sv) == 5
    assert ScrollView.is_following_end(sv) == false
    ScrollView.update_layout(sv, 50, 10)
    assert ScrollView.scroll_top(sv) == 5
    ScrollView.scroll_to_end(sv)
    assert ScrollView.scroll_top(sv) == 40
    assert ScrollView.is_following_end(sv) == true
  end

  test "clamping" do
    tui = make_tui()
    sv = ScrollView.new(tui, follow_end: false)
    ScrollView.update_layout(sv, 30, 10)
    assert ScrollView.scroll_top(sv) == 0
    ScrollView.scroll_to(sv, 100)
    assert ScrollView.scroll_top(sv) == 20
    assert ScrollView.is_following_end(sv) == false
    remainder = ScrollView.scroll_by(sv, -30)
    assert ScrollView.scroll_top(sv) == 0
    assert remainder == -10
    ScrollView.scroll_to(sv, 10)
    ScrollView.update_layout(sv, 15, 10)
    assert ScrollView.scroll_top(sv) == 5
  end

  test "scroll by remainder" do
    tui = make_tui()
    sv = ScrollView.new(tui)
    ScrollView.update_layout(sv, 30, 10)
    assert ScrollView.scroll_by(sv, 0) == 0
    assert ScrollView.scroll_by(sv, -5) == 0
    assert ScrollView.scroll_top(sv) == 15
    assert ScrollView.scroll_by(sv, -100) == -85
    assert ScrollView.scroll_top(sv) == 0
    assert ScrollView.scroll_by(sv, 5) == 0
    assert ScrollView.scroll_top(sv) == 5
  end
end
