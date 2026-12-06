defmodule AgentTui.ScrollView do
  alias AgentTui.Ref

  defstruct internal_scroll_top: 0,
            internal_content_height: 0,
            internal_viewport_height: 0,
            following_end: true,
            follow_end: true

  def new(opts \\ []) do
    follow_end = Keyword.get(opts, :follow_end, true)

    Ref.new(%__MODULE__{
      following_end: follow_end,
      follow_end: follow_end
    })
  end

  def scroll_top(ref), do: Ref.get(ref).internal_scroll_top
  def content_height(ref), do: Ref.get(ref).internal_content_height
  def viewport_height(ref), do: Ref.get(ref).internal_viewport_height
  def is_following_end(ref), do: Ref.get(ref).following_end
  def follow_end(ref), do: Ref.get(ref).follow_end

  defp max_scroll_top(%__MODULE__{} = state) do
    max(0, state.internal_content_height - state.internal_viewport_height)
  end

  def scroll_to(ref, requested) do
    Ref.update(ref, fn state ->
      max_top = max_scroll_top(state)
      next = max(0, min(max_top, requested))

      %{
        state
        | internal_scroll_top: next,
          following_end: state.follow_end and next == max_top
      }
    end)
  end

  def scroll_by(ref, lines) do
    state = Ref.get(ref)

    if lines == 0 do
      0
    else
      max_top = max_scroll_top(state)

      start =
        if state.following_end, do: max_top, else: state.internal_scroll_top

      next = max(0, min(max_top, start + lines))
      moved = next - start

      Ref.put(ref, %{
        state
        | internal_scroll_top: next,
          following_end: state.follow_end and next == max_top
      })

      lines - moved
    end
  end

  def scroll_to_start(ref) do
    Ref.update(ref, fn state ->
      %{
        state
        | internal_scroll_top: 0,
          following_end:
            state.follow_end and
              state.internal_content_height <= state.internal_viewport_height
      }
    end)
  end

  def scroll_to_end(ref) do
    Ref.update(ref, fn state ->
      %{
        state
        | internal_scroll_top: max_scroll_top(state),
          following_end: state.follow_end
      }
    end)
  end

  def update_layout(ref, content_height, viewport_height) do
    Ref.update(ref, fn state ->
      state = %{
        state
        | internal_content_height: max(0, content_height),
          internal_viewport_height: max(0, viewport_height)
      }

      max_top = max_scroll_top(state)

      state =
        if state.following_end do
          %{state | internal_scroll_top: max_top}
        else
          %{
            state
            | internal_scroll_top:
                max(0, min(state.internal_scroll_top, max_top))
          }
        end

      if state.follow_end and state.internal_scroll_top == max_top do
        %{state | following_end: true}
      else
        state
      end
    end)
  end
end
