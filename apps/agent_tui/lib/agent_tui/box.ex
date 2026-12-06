defmodule AgentTui.Box do
  alias AgentTui.{Component, Env, Tui, Utils}

  defmodule ChildLines do
    @enforce_keys [:width, :children, :parts, :lines]
    defstruct [:width, :children, :parts, :lines]
  end

  defmodule Cache do
    @enforce_keys [:child_lines, :width, :bg_sample, :lines]
    defstruct [:child_lines, :width, :bg_sample, :lines]
  end

  defstruct children: [],
            padding_x: 1,
            padding_y: 1,
            bg_fn: nil,
            cache: nil,
            child_lines: nil

  def init(opts \\ []) do
    %__MODULE__{
      padding_x: Keyword.get(opts, :padding_x, 1),
      padding_y: Keyword.get(opts, :padding_y, 1),
      bg_fn: Keyword.get(opts, :bg_fn)
    }
  end

  def new(tui, opts \\ []), do: Tui.register(tui, __MODULE__, opts)

  def add_child(component, child) do
    Component.update(component, fn s ->
      invalidate_cache(%{s | children: s.children ++ [child]})
    end)
  end

  def remove_child(component, child) do
    Component.update(component, fn s ->
      invalidate_cache(%{s | children: Enum.reject(s.children, &(&1 == child))})
    end)
  end

  def clear(component) do
    Component.update(component, fn s ->
      invalidate_cache(%{s | children: []})
    end)
  end

  def children(component), do: Component.state(component).children

  def set_bg_fn(component, bg_fn) do
    Component.update(component, fn s -> %{s | bg_fn: bg_fn} end)
  end

  def set_padding_x(component, n) do
    Component.update(component, fn s ->
      invalidate_cache(%{s | padding_x: n})
    end)
  end

  def invalidate(component) do
    Component.update(component, &invalidate_cache/1)
  end

  def render(state, width, %Env{} = env) do
    case state.children do
      [] ->
        {[], state}

      children ->
        content_width = max(1, width - state.padding_x * 2)

        child_lines =
          render_child_lines(env, children, content_width, state.child_lines)

        cl_lines = child_lines.lines

        if cl_lines == [] do
          {[], %{state | child_lines: child_lines}}
        else
          bg_sample = if state.bg_fn, do: state.bg_fn.("test"), else: nil

          cache_hit =
            case state.cache do
              %Cache{child_lines: ccl, width: cw, bg_sample: cbs} ->
                ccl == child_lines and cw == width and cbs == bg_sample

              nil ->
                false
            end

          {result, state} =
            if cache_hit do
              {state.cache.lines, state}
            else
              top_padding =
                List.duplicate(apply_bg(state, "", width), state.padding_y)

              content =
                Enum.map(cl_lines, fn line ->
                  apply_bg(
                    state,
                    String.duplicate(" ", state.padding_x) <> line,
                    width
                  )
                end)

              bottom_padding =
                List.duplicate(apply_bg(state, "", width), state.padding_y)

              result = top_padding ++ content ++ bottom_padding

              {result,
               %{
                 state
                 | cache: %Cache{
                     child_lines: child_lines,
                     width: width,
                     bg_sample: bg_sample,
                     lines: result
                   }
               }}
            end

          {result, %{state | child_lines: child_lines}}
        end
    end
  end

  def render_child_lines(%Env{} = env, children, width, previous) do
    parts =
      Enum.map(children, fn child ->
        Env.render_component(env, child, width)
      end)

    unchanged =
      case previous do
        %ChildLines{width: ^width, children: prev_children, parts: prev_parts} ->
          length(prev_children) == length(children) and
            children
            |> Enum.zip(prev_children)
            |> Enum.zip(parts)
            |> Enum.zip(prev_parts)
            |> Enum.all?(fn {{{child, prev_child}, part}, prev_part} ->
              child == prev_child and part == prev_part
            end)

        _ ->
          false
      end

    if unchanged do
      previous
    else
      %ChildLines{
        width: width,
        children: children,
        parts: parts,
        lines: List.flatten(parts)
      }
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
