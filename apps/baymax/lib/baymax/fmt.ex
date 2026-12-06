defmodule Baymax.Fmt do
  @moduledoc false

  alias AgentTui.Theme

  def accent(s), do: Theme.accent(s)
  def dim(s), do: Theme.dim(s)
  def green(s), do: Theme.green(s)
  def red(s), do: Theme.red(s)
  def yellow(s), do: Theme.yellow(s)
  def blue(s), do: Theme.blue(s)

  def format_duration(seconds) do
    total = max(0, round(seconds))

    if total < 60 do
      "#{total}s"
    else
      seconds_part =
        Integer.to_string(rem(total, 60)) |> String.pad_leading(2, "0")

      "#{div(total, 60)}m #{seconds_part}s"
    end
  end

  def format_short_duration(seconds) do
    if seconds < 10.0 do
      :io_lib.format("~.1fs", [seconds]) |> IO.iodata_to_binary()
    else
      format_duration(seconds)
    end
  end

  def abbreviate_home(path) do
    case System.get_env("HOME") do
      nil ->
        path

      home ->
        if path == home do
          "~"
        else
          String.replace_prefix(path, home <> "/", "~/")
        end
    end
  end
end
