defmodule AgentTui.Text do
  alias AgentTui.{Component, Ref, Utils}

  defstruct text: "",
            padding_x: 1,
            padding_y: 1,
            bg_fn: nil,
            cached_text: nil,
            cached_width: nil,
            cached_lines: nil

  def new(opts \\ []) do
    Component.new(__MODULE__, %__MODULE__{
      text: Keyword.get(opts, :text_value, ""),
      padding_x: Keyword.get(opts, :padding_x, 1),
      padding_y: Keyword.get(opts, :padding_y, 1),
      bg_fn: Keyword.get(opts, :bg_fn)
    })
  end

  def set_text(component, new_text) do
    Ref.update(component.ref, fn state ->
      if state.text == new_text do
        state
      else
        drop_cache(%{state | text: new_text})
      end
    end)
  end

  def set_custom_bg_fn(component, bg_fn) do
    Ref.update(component.ref, fn state ->
      drop_cache(%{state | bg_fn: bg_fn})
    end)
  end

  def set_padding_x(component, n) do
    Ref.update(component.ref, fn state ->
      invalidate_state(%{state | padding_x: n})
    end)
  end

  def invalidate(component) do
    Ref.update(component.ref, &invalidate_state/1)
  end

  def render(component, width) do
    state = Component.state(component)
    {lines, state} = render_impl(state, width)
    Ref.put(component.ref, state)
    lines
  end

  def render_impl(state, width) do
    cache_hit =
      case state do
        %__MODULE__{cached_lines: lines, cached_text: t, cached_width: w}
        when lines != [] and t == state.text and w == width ->
          true

        _ ->
          false
      end

    cond do
      cache_hit ->
        {state.cached_lines, state}

      String.trim(state.text) == "" ->
        state = %{
          state
          | cached_text: state.text,
            cached_width: width,
            cached_lines: []
        }

        {[], state}

      true ->
        normalized_text = String.replace(state.text, "\t", "   ")

        padding_x = min(state.padding_x, max(0, div(width - 1, 2)))
        content_width = max(1, width - padding_x * 2)

        wrapped_lines =
          Utils.wrap_text_with_ansi(normalized_text, content_width)

        margin = String.duplicate(" ", padding_x)

        content_lines =
          Enum.map(wrapped_lines, fn line ->
            line_with_margins = margin <> line <> margin

            case state.bg_fn do
              nil ->
                visible_len = Utils.visible_width(line_with_margins)

                line_with_margins <>
                  String.duplicate(" ", max(0, width - visible_len))

              bg_fn ->
                Utils.apply_background_to_line(line_with_margins, width, bg_fn)
            end
          end)

        empty_line = String.duplicate(" ", width)

        empty_lines =
          List.duplicate(
            case state.bg_fn do
              nil -> empty_line
              bg_fn -> Utils.apply_background_to_line(empty_line, width, bg_fn)
            end,
            state.padding_y
          )

        result = empty_lines ++ content_lines ++ empty_lines

        state = %{
          state
          | cached_text: state.text,
            cached_width: width,
            cached_lines: result
        }

        if result != [] do
          {result, state}
        else
          {[""], state}
        end
    end
  end

  defp invalidate_state(state), do: drop_cache(state)

  defp drop_cache(state) do
    %{state | cached_text: nil, cached_width: nil, cached_lines: nil}
  end
end
