defmodule Baymax.AppTest do
  use ExUnit.Case, async: true

  alias Baymax.App

  test "escape stops agent" do
    aborts = fn data -> App.escape_stops_agent(true, false, data) end
    idle = fn data -> App.escape_stops_agent(false, false, data) end
    palette = fn data -> App.escape_stops_agent(true, true, data) end

    assert aborts.("\e") == true
    assert aborts.("a") == false
    assert idle.("\e") == false
    assert palette.("\e") == false
  end
end
