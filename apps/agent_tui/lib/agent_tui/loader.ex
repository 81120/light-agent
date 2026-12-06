defmodule AgentTui.Loader do
  alias AgentTui.{Component, Ref, Text, Tui}

  defmodule Indicator do
    @enforce_keys [:li_frames, :li_interval_ms]
    defstruct [:li_frames, :li_interval_ms]
  end

  @default_frames ["⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"]
  @default_interval_ms 80

  def default_frames, do: @default_frames
  def default_interval_ms, do: @default_interval_ms

  defstruct tui: nil,
            spinner_color_fn: nil,
            message_color_fn: nil,
            frames: @default_frames,
            interval_ms: @default_interval_ms,
            current_frame: 0,
            animation_running: false,
            render_indicator_verbatim: false,
            message: "Loading...",
            text: "",
            padding_x: 1,
            padding_y: 0,
            bg_fn: nil,
            cached_text: nil,
            cached_width: nil,
            cached_lines: nil

  def new(tui, spinner_color_fn, message_color_fn, opts \\ []) do
    message = Keyword.get(opts, :message, "Loading...")
    indicator = Keyword.get(opts, :indicator)

    component =
      Component.new(__MODULE__, %__MODULE__{
        tui: tui,
        spinner_color_fn: spinner_color_fn,
        message_color_fn: message_color_fn,
        message: message,
        text: "",
        padding_x: 1,
        padding_y: 0
      })

    set_indicator(component, indicator)
    component
  end

  def start(component) do
    update_display(component)
    restart_animation(component)
  end

  def stop(component) do
    Ref.update(component.ref, fn s -> %{s | animation_running: false} end)
  end

  def set_message(component, new_message) do
    Ref.update(component.ref, fn s -> %{s | message: new_message} end)
    update_display(component)
  end

  def invalidate(component) do
    Ref.update(component.ref, fn s -> drop_cache(s) end)
    update_display(component)
  end

  def set_indicator(component, nil) do
    Ref.update(component.ref, fn s ->
      %{
        s
        | render_indicator_verbatim: false,
          frames: @default_frames,
          interval_ms: @default_interval_ms,
          current_frame: 0
      }
    end)

    start(component)
  end

  def set_indicator(component, %Indicator{
        li_frames: frames,
        li_interval_ms: interval_ms
      }) do
    interval = if interval_ms > 0, do: interval_ms, else: @default_interval_ms

    Ref.update(component.ref, fn s ->
      %{
        s
        | render_indicator_verbatim: true,
          frames: frames,
          interval_ms: interval,
          current_frame: 0
      }
    end)

    start(component)
  end

  def render(component, width) do
    state = Component.state(component)
    {lines, state} = Text.render_impl(state, width)
    Ref.put(component.ref, state)
    ["" | lines]
  end

  defp restart_animation(component) do
    stop(component)
    s = Component.state(component)

    if length(s.frames) > 1 do
      Ref.update(component.ref, fn st -> %{st | animation_running: true} end)
      Tui.fork_fiber(s.tui, fn -> animation_loop(component) end)
    end
  end

  defp animation_loop(component) do
    s = Component.state(component)

    if s.animation_running do
      Tui.sleep(s.tui, s.interval_ms / 1000)

      s = Component.state(component)

      if s.animation_running do
        Ref.update(component.ref, fn st ->
          %{st | current_frame: rem(st.current_frame + 1, length(st.frames))}
        end)

        update_display(component)
        animation_loop(component)
      end
    end
  end

  defp update_display(component) do
    s = Component.state(component)
    rendered_frame = get_rendered_indicator(s)

    indicator = if rendered_frame != "", do: rendered_frame <> " ", else: ""

    Text.set_text(component, indicator <> s.message_color_fn.(s.message))
    Tui.request_render(s.tui)
  end

  defp get_rendered_indicator(s) do
    frame = Enum.at(s.frames, s.current_frame) || ""

    if s.render_indicator_verbatim,
      do: frame,
      else: s.spinner_color_fn.(frame)
  end

  defp drop_cache(state),
    do: %{state | cached_text: nil, cached_width: nil, cached_lines: nil}
end
