defmodule AgentTui.Loader do
  alias AgentTui.{Component, Text, Tui}

  defmodule Indicator do
    @enforce_keys [:frames, :interval_ms]
    defstruct [:frames, :interval_ms]
  end

  @default_frames ["⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"]
  @default_interval_ms 80

  def default_frames, do: @default_frames
  def default_interval_ms, do: @default_interval_ms

  defstruct spinner_color_fn: nil,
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

  def init(opts \\ []) do
    state = %__MODULE__{
      spinner_color_fn: Keyword.fetch!(opts, :spinner_color_fn),
      message_color_fn: Keyword.fetch!(opts, :message_color_fn),
      message: Keyword.get(opts, :message, "Loading..."),
      padding_x: 1,
      padding_y: 0
    }

    state
    |> set_indicator_state(Keyword.get(opts, :indicator))
    |> update_display()
  end

  def new(tui, spinner_color_fn, message_color_fn, opts \\ []) do
    Tui.register(
      tui,
      __MODULE__,
      Keyword.merge(opts,
        spinner_color_fn: spinner_color_fn,
        message_color_fn: message_color_fn
      )
    )
  end

  def start(component) do
    Component.update(component, &update_display/1)
    restart_animation(component)
  end

  def stop(component) do
    Component.stop_interval(component)
    Component.update(component, &%{&1 | animation_running: false})
  end

  def set_message(component, new_message) do
    Component.update(component, fn s ->
      update_display(%{s | message: new_message})
    end)
  end

  def invalidate(component) do
    Component.update(component, fn s ->
      update_display(drop_cache(s))
    end)
  end

  def set_indicator(component, nil) do
    Component.update(component, fn s ->
      set_indicator_state(
        %{
          s
          | render_indicator_verbatim: false,
            frames: @default_frames,
            interval_ms: @default_interval_ms,
            current_frame: 0
        },
        nil
      )
    end)

    start(component)
  end

  def set_indicator(component, %Indicator{} = indicator) do
    Component.update(component, fn s ->
      set_indicator_state(%{s | current_frame: 0}, indicator)
    end)

    start(component)
  end

  def tick(state) do
    update_display(%{
      state
      | current_frame: rem(state.current_frame + 1, length(state.frames))
    })
  end

  def render(state, width, _env) do
    {lines, state} = Text.render_impl(state, width)
    {["" | lines], state}
  end

  defp set_indicator_state(state, nil) do
    %{
      state
      | render_indicator_verbatim: false,
        frames: @default_frames,
        interval_ms: @default_interval_ms,
        current_frame: 0
    }
  end

  defp set_indicator_state(state, %Indicator{
         frames: frames,
         interval_ms: interval_ms
       }) do
    interval = if interval_ms > 0, do: interval_ms, else: @default_interval_ms

    %{
      state
      | render_indicator_verbatim: true,
        frames: frames,
        interval_ms: interval,
        current_frame: 0
    }
  end

  defp restart_animation(component) do
    Component.stop_interval(component)
    state = Component.state(component)

    if length(state.frames) > 1 do
      Component.update(component, &%{&1 | animation_running: true})
      Component.start_interval(component, state.interval_ms)
    end
  end

  defp update_display(state) do
    rendered_frame = get_rendered_indicator(state)
    indicator = if rendered_frame != "", do: rendered_frame <> " ", else: ""

    Text.set_text_state(
      drop_cache(state),
      indicator <> state.message_color_fn.(state.message)
    )
  end

  defp get_rendered_indicator(state) do
    frame = Enum.at(state.frames, state.current_frame) || ""

    if state.render_indicator_verbatim,
      do: frame,
      else: state.spinner_color_fn.(frame)
  end

  defp drop_cache(state) do
    %{state | cached_text: nil, cached_width: nil, cached_lines: nil}
  end
end
