defmodule AgentTui.Style do
  def sgr(codes) do
    "\e[" <> Enum.join(codes, ";") <> "m"
  end

  defp styled(s, open, close) do
    if s == "", do: "", else: open <> s <> close
  end

  def bold(s), do: styled(s, sgr(["1"]), sgr(["22"]))
  def dim(s), do: styled(s, sgr(["2"]), sgr(["22"]))
  def italic(s), do: styled(s, sgr(["3"]), sgr(["23"]))
  def underline(s), do: styled(s, sgr(["4"]), sgr(["24"]))
  def blink(s), do: styled(s, sgr(["5"]), sgr(["25"]))
  def inverse(s), do: styled(s, sgr(["7"]), sgr(["27"]))
  def hidden(s), do: styled(s, sgr(["8"]), sgr(["28"]))
  def strikethrough(s), do: styled(s, sgr(["9"]), sgr(["29"]))

  def fg_code(color) do
    basic_fg_code(color)
  end

  defp basic_fg_code(:black), do: 30
  defp basic_fg_code(:red), do: 31
  defp basic_fg_code(:green), do: 32
  defp basic_fg_code(:yellow), do: 33
  defp basic_fg_code(:blue), do: 34
  defp basic_fg_code(:magenta), do: 35
  defp basic_fg_code(:cyan), do: 36
  defp basic_fg_code(:white), do: 37
  defp basic_fg_code(:bright_black), do: 90
  defp basic_fg_code(:bright_red), do: 91
  defp basic_fg_code(:bright_green), do: 92
  defp basic_fg_code(:bright_yellow), do: 93
  defp basic_fg_code(:bright_blue), do: 94
  defp basic_fg_code(:bright_magenta), do: 95
  defp basic_fg_code(:bright_cyan), do: 96
  defp basic_fg_code(:bright_white), do: 97

  def fg(color, s) do
    styled(s, sgr([Integer.to_string(basic_fg_code(color))]), sgr(["39"]))
  end

  def bg(color, s) do
    styled(s, sgr([Integer.to_string(basic_fg_code(color) + 10)]), sgr(["49"]))
  end

  def gray(s), do: fg(:bright_black, s)

  def fg_rgb(r, g, b, s) do
    styled(
      s,
      sgr([
        "38",
        "2",
        Integer.to_string(r),
        Integer.to_string(g),
        Integer.to_string(b)
      ]),
      sgr(["39"])
    )
  end

  def bg_rgb(r, g, b, s) do
    styled(
      s,
      sgr([
        "48",
        "2",
        Integer.to_string(r),
        Integer.to_string(g),
        Integer.to_string(b)
      ]),
      sgr(["49"])
    )
  end

  def fg_256(n, s),
    do: styled(s, sgr(["38", "5", Integer.to_string(n)]), sgr(["39"]))

  def bg_256(n, s),
    do: styled(s, sgr(["48", "5", Integer.to_string(n)]), sgr(["49"]))

  def cyan(s), do: fg(:cyan, s)
end
