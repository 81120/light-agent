defmodule Baymax.FmtTest do
  use ExUnit.Case, async: true

  alias Baymax.Fmt

  test "format_duration" do
    assert Fmt.format_duration(0.0) == "0s"
    assert Fmt.format_duration(5.0) == "5s"
    assert Fmt.format_duration(59.4) == "59s"
    assert Fmt.format_duration(125.0) == "2m 05s"
    assert Fmt.format_duration(3599.4) == "59m 59s"
  end

  test "format_short_duration" do
    assert Fmt.format_short_duration(1.23) == "1.2s"
    assert Fmt.format_short_duration(9.94) == "9.9s"
    assert Fmt.format_short_duration(12.0) == "12s"
  end

  test "abbreviate_home" do
    assert Fmt.abbreviate_home("/usr/local/bin") == "/usr/local/bin"

    case System.get_env("HOME") do
      nil ->
        :ok

      home ->
        assert Fmt.abbreviate_home(home) == "~"
        assert Fmt.abbreviate_home(home <> "/code") == "~/code"
    end
  end
end
