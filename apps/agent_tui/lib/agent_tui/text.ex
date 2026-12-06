defmodule AgentTui.Text do
  alias AgentTui.{Component, Tui, Utils}

  defstruct text: "",
            padding_x: 1,
            padding_y: 1,
            bg_fn: nil,
            cached_text: nil,
            cached_width: nil,
            cached_lines: nil

  def init(opts \\ []) do
    %__MODULE__{
      text: Keyword.get(opts, :text_value, ""),
      padding_x: Keyword.get(opts, :padding_x, 1),
      padding_y: Keyword.get(opts, :padding_y, 1),
      bg_fn: Keyword.get(opts, :bg_fn)
    }
  end

  def new(tui, opts \\ []), do: Tui.register(tui, __MODULE__, opts)

  def set_text(component, new_text) do
    Component.update(component, &set_text_state(&1, new_text))
  end

  def set_text_state(state, new_text) do
    if state.text == new_text do
      state
    else
      drop_cache(%{state | text: new_text})
    end
  end

  def set_custom_bg_fn(component, bg_fn) do
    Component.update(component, &drop_cache(%{&1 | bg_fn: bg_fn}))
  end

  def set_padding_x(component, n) do
    Component.update(component, &invalidate_state(%{&1 | padding_x: n}))
  end

  def invalidate(component),
    do: Component.update(component, &invalidate_state/1)

  def invalidate_state(state), do: drop_cache(state)

  def render(state, width, _env), do: render_impl(state, width)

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

  defp drop_cache(state) do
    %{state | cached_text: nil, cached_width: nil, cached_lines: nil}
  end
end
