defmodule AgentTui.ScrollViewTest do
  use ExUnit.Case, async: true

  alias AgentTui.ScrollView

  test "follow end" do
    sv = ScrollView.new()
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
    sv = ScrollView.new(follow_end: false)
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
end
