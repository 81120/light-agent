defmodule Baymax.ConfigTest do
  use ExUnit.Case, async: true

  alias Baymax.Config

  test "unset variable is nil" do
    assert Config.get_config(["BAYMAX_TEST_UNSET_VARIABLE"]) == nil
  end
end
