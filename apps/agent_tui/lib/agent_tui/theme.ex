defmodule AgentTui.Theme do
  alias AgentTui.Utils

  defmodule Color do
    @enforce_keys [:r, :g, :b]
    defstruct [:r, :g, :b]
  end

  alias Color

  def fg_code(%Color{r: r, g: g, b: b}), do: "\e[38;2;#{r};#{g};#{b}m"
  def bg_code(%Color{r: r, g: g, b: b}), do: "\e[48;2;#{r};#{g};#{b}m"

  def default_fg_color, do: %Color{r: 192, g: 202, b: 245}
  def default_bg_color, do: %Color{r: 26, g: 27, b: 38}
  def panel_bg_color, do: %Color{r: 36, g: 40, b: 59}
  def panel_alt_bg_color, do: %Color{r: 31, g: 35, b: 53}
  def dim_color, do: %Color{r: 115, g: 122, b: 162}
  def border_color, do: %Color{r: 59, g: 66, b: 97}
  def accent_color, do: %Color{r: 255, g: 175, b: 135}
  def pink_color, do: %Color{r: 215, g: 95, b: 135}
  def green_color, do: %Color{r: 158, g: 206, b: 106}
  def red_color, do: %Color{r: 219, g: 75, b: 75}
  def yellow_color, do: %Color{r: 224, g: 175, b: 104}
  def blue_color, do: %Color{r: 122, g: 162, b: 247}

  def fg(%Color{} = color, s), do: fg_code(color) <> s <> "\e[39m"
  def bg(%Color{} = color, s), do: bg_code(color) <> s <> "\e[49m"

  def bold(s), do: "\e[1m" <> s <> "\e[22m"
  def dim(s), do: fg(dim_color(), s)
  def border(s), do: fg(border_color(), s)
  def accent(s), do: fg(accent_color(), s)
  def pink(s), do: fg(pink_color(), s)
  def green(s), do: fg(green_color(), s)
  def red(s), do: fg(red_color(), s)
  def yellow(s), do: fg(yellow_color(), s)
  def blue(s), do: fg(blue_color(), s)

  def default_fg, do: fg_code(default_fg_color())
  def default_bg, do: bg_code(default_bg_color())
  def default_style, do: default_fg() <> default_bg()
  def panel_style, do: default_fg() <> bg_code(panel_bg_color())
  def panel_alt_style, do: default_fg() <> bg_code(panel_alt_bg_color())

  def reapply_style(style, s) do
    s
    |> String.replace("\e[0m", "\e[0m" <> style)
    |> String.replace("\e[39m", "\e[39m" <> style)
    |> String.replace("\e[49m", "\e[49m" <> style)
  end

  def paint_line(style, width, line) do
    padding = max(0, width - Utils.visible_width(line))

    style <>
      reapply_style(style, line <> String.duplicate(" ", padding)) <> "\e[0m"
  end
end
