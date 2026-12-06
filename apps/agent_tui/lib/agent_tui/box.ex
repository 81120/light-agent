defmodule AgentTui.Box do
  alias AgentTui.{Component, Ref, Utils}

  defmodule Cache do
    @enforce_keys [:bc_child_lines, :bc_width, :bc_bg_sample, :bc_lines]
    defstruct [:bc_child_lines, :bc_width, :bc_bg_sample, :bc_lines]
  end

  defstruct children: [],
            padding_x: 1,
            padding_y: 1,
            bg_fn: nil,
            cache: nil,
            child_lines: nil

  def new(opts \\ []) do
    Component.new(__MODULE__, %__MODULE__{
      padding_x: Keyword.get(opts, :padding_x, 1),
      padding_y: Keyword.get(opts, :padding_y, 1),
      bg_fn: Keyword.get(opts, :bg_fn)
    })
  end

  def add_child(component, child) do
    Ref.update(component.ref, fn s ->
      invalidate_cache(%{s | children: s.children ++ [child]})
    end)

    component
  end

  def remove_child(component, child) do
    Ref.update(component.ref, fn s ->
      invalidate_cache(%{s | children: Enum.reject(s.children, &(&1 == child))})
    end)

    component
  end

  def clear(component) do
    Ref.update(component.ref, fn s -> invalidate_cache(%{s | children: []}) end)
    component
  end

  def children(component), do: Component.state(component).children

  def set_bg_fn(component, bg_fn) do
    Ref.update(component.ref, fn s -> %{s | bg_fn: bg_fn} end)
  end

  def set_padding_x(component, n) do
    Ref.update(component.ref, fn s -> invalidate_cache(%{s | padding_x: n}) end)
  end

  def invalidate(component) do
    Ref.update(component.ref, fn s -> invalidate_cache(s) end)
    Enum.each(children(component), &Component.invalidate/1)
  end

  def render(component, width) do
    state = Component.state(component)

    case state.children do
      [] ->
        []

      children ->
        content_width = max(1, width - state.padding_x * 2)
        left_pad = String.duplicate(" ", state.padding_x)

        cl =
          Component.render_child_lines(
            children,
            content_width,
            state.child_lines
          )

        cl_lines = cl.cl_lines

        if cl_lines == [] do
          Ref.put(component.ref, %{state | child_lines: cl})
          []
        else
          bg_sample = if state.bg_fn, do: state.bg_fn.("test"), else: nil

          cache_hit =
            case state.cache do
              %Cache{bc_child_lines: ccl, bc_width: cw, bc_bg_sample: cbs} ->
                ccl == cl and cw == width and cbs == bg_sample

              nil ->
                false
            end

          {result, state} =
            if cache_hit do
              {state.cache.bc_lines, state}
            else
              top_padding =
                List.duplicate(apply_bg(state, "", width), state.padding_y)

              content =
                Enum.map(cl_lines, fn line ->
                  apply_bg(state, left_pad <> line, width)
                end)

              bottom_padding =
                List.duplicate(apply_bg(state, "", width), state.padding_y)

              result = top_padding ++ content ++ bottom_padding

              {result,
               %{
                 state
                 | cache: %Cache{
                     bc_child_lines: cl,
                     bc_width: width,
                     bc_bg_sample: bg_sample,
                     bc_lines: result
                   }
               }}
            end

          Ref.put(component.ref, %{state | child_lines: cl})
          result
        end
    end
  end

  defp invalidate_cache(state), do: %{state | cache: nil, child_lines: nil}

  defp apply_bg(state, line, width) do
    vis_len = Utils.visible_width(line)
    pad_needed = max(0, width - vis_len)
    padded = line <> String.duplicate(" ", pad_needed)

    case state.bg_fn do
      nil -> padded
      bg_fn -> bg_fn.(padded)
    end
  end
end
