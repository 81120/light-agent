defmodule AgentTui.ScrollView do
  alias AgentTui.{Component, Tui}

  defstruct scroll_top: 0,
            content_height: 0,
            viewport_height: 0,
            following_end: true,
            follow_end: true

  def new(tui, opts \\ []), do: Tui.register(tui, __MODULE__, opts)

  def init(opts \\ []) do
    follow_end = Keyword.get(opts, :follow_end, true)

    %__MODULE__{
      following_end: follow_end,
      follow_end: follow_end
    }
  end

  def scroll_top(%Component{} = component),
    do: Component.state(component).scroll_top

  def content_height(%Component{} = component),
    do: Component.state(component).content_height

  def viewport_height(%Component{} = component),
    do: Component.state(component).viewport_height

  def is_following_end(%Component{} = component),
    do: Component.state(component).following_end

  def follow_end(%Component{} = component),
    do: Component.state(component).follow_end

  def update_layout(%Component{} = component, content_height, viewport_height) do
    Component.update(
      component,
      &update_layout_state(&1, content_height, viewport_height)
    )
  end

  def scroll_to(%Component{} = component, requested) do
    Component.update(component, &scroll_to_state(&1, requested))
  end

  def scroll_by(%Component{} = component, lines) do
    Component.state(component)
    |> scroll_by_state(lines)
    |> then(fn {state, moved} ->
      Component.update(component, fn _ -> state end)
      lines - moved
    end)
  end

  def scroll_to_start(%Component{} = component) do
    Component.update(component, &scroll_to_start_state/1)
  end

  def scroll_to_end(%Component{} = component) do
    Component.update(component, &scroll_to_end_state/1)
  end

  def scroll_to_state(state, requested) do
    max_top = max_scroll_top(state)
    next = max(0, min(max_top, requested))

    %{
      state
      | scroll_top: next,
        following_end: state.follow_end and next == max_top
    }
  end

  def scroll_by_state(state, lines) do
    if lines == 0 do
      {state, 0}
    else
      max_top = max_scroll_top(state)
      start = if state.following_end, do: max_top, else: state.scroll_top
      next = max(0, min(max_top, start + lines))
      moved = next - start

      {%{
         state
         | scroll_top: next,
           following_end: state.follow_end and next == max_top
       }, moved}
    end
  end

  def scroll_to_start_state(state) do
    %{
      state
      | scroll_top: 0,
        following_end:
          state.follow_end and state.content_height <= state.viewport_height
    }
  end

  def scroll_to_end_state(state) do
    %{
      state
      | scroll_top: max_scroll_top(state),
        following_end: state.follow_end
    }
  end

  def update_layout_state(state, content_height, viewport_height) do
    state = %{
      state
      | content_height: max(0, content_height),
        viewport_height: max(0, viewport_height)
    }

    max_top = max_scroll_top(state)

    state =
      if state.following_end do
        %{state | scroll_top: max_top}
      else
        %{state | scroll_top: max(0, min(state.scroll_top, max_top))}
      end

    if state.follow_end and state.scroll_top == max_top do
      %{state | following_end: true}
    else
      state
    end
  end

  defp max_scroll_top(state) do
    max(0, state.content_height - state.viewport_height)
  end
end
