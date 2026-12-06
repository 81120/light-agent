defmodule AgentTui.Layout do
  @moduledoc false

  alias AgentTui.{Env, ScrollView, Theme, Tui, Utils}

  @int_max 4_611_686_018_427_387_903

  defmodule Rect do
    @moduledoc false
    @enforce_keys [:x, :y, :width, :height]
    defstruct [:x, :y, :width, :height]
  end

  defmodule Opts do
    @moduledoc false
    defstruct basis: nil,
              grow: 0,
              shrink: 1,
              min: 0,
              max: nil,
              visible: nil,
              bg: nil
  end

  defmodule Box do
    @moduledoc false
    defstruct component: nil,
              rect: nil,
              clip: nil,
              children: [],
              lines: nil,
              line_offset: 0,
              scroll_view: nil,
              bg: nil
  end

  defmodule Frame do
    @moduledoc false
    defstruct lines: [],
              root: nil,
              primary_scroll_view: nil
  end

  def default_opts do
    opts()
  end

  def opts(opts \\ []) do
    %Opts{
      basis: opts[:basis],
      grow: opts[:grow] || 0,
      shrink: opts[:shrink] || 1,
      min: opts[:min_size] || 0,
      max: opts[:max_size] || @int_max,
      visible: opts[:visible],
      bg: opts[:bg]
    }
  end

  def intersect_rect(a, b) do
    x = max(a.x, b.x)
    y = max(a.y, b.y)
    right = min(a.x + a.width, b.x + b.width)
    bottom = min(a.y + a.height, b.y + b.height)

    %Rect{x: x, y: y, width: max(0, right - x), height: max(0, bottom - y)}
  end

  def clamp_size(size, o) do
    max(o.min, min(o.max, max(0, size)))
  end

  def allocate_stack_sizes(opts, intrinsic, available, gap) do
    sizes =
      opts
      |> Enum.zip(intrinsic)
      |> Enum.map(fn {o, v} -> clamp_size(o.basis || v, o) end)

    case available do
      nil ->
        sizes

      available ->
        gap_total = max(0, length(opts) - 1) * gap
        content = max(0, available - gap_total)
        total = Enum.sum(sizes)

        cond do
          total < content -> distribute(sizes, opts, content - total, :grow)
          total > content -> distribute(sizes, opts, total - content, :shrink)
          true -> sizes
        end
    end
  end

  defp distribute(sizes, opts, amount, mode) do
    if amount > 0 do
      {sizes, remaining, distributed} =
        distribute_pass(sizes, opts, amount, mode)

      if distributed > 0 and remaining > 0 do
        distribute(sizes, opts, remaining, mode)
      else
        sizes
      end
    else
      sizes
    end
  end

  defp distribute_pass(sizes, opts, amount, mode) do
    candidates =
      sizes
      |> Enum.with_index()
      |> Enum.filter(fn {size, i} ->
        eligible?(mode, Enum.at(opts, i), size)
      end)
      |> Enum.map(fn {_size, i} -> i end)

    if candidates == [] do
      {sizes, amount, 0}
    else
      total_weight =
        Enum.sum(
          Enum.map(candidates, fn i ->
            distribution_weight(mode, Enum.at(opts, i), Enum.at(sizes, i))
          end)
        )

      if total_weight > 0 do
        apply_distribution(
          sizes,
          opts,
          amount,
          mode,
          candidates,
          total_weight,
          0
        )
      else
        {sizes, amount, 0}
      end
    end
  end

  defp apply_distribution(
         sizes,
         _opts,
         remaining,
         _mode,
         [],
         _total_weight,
         distributed
       ) do
    {sizes, remaining, distributed}
  end

  defp apply_distribution(
         sizes,
         opts,
         remaining,
         mode,
         [i | rest],
         total_weight,
         distributed
       ) do
    if remaining > 0 do
      o = Enum.at(opts, i)
      size = Enum.at(sizes, i)
      weight = distribution_weight(mode, o, size)
      proposed = max(1, div(remaining * weight, total_weight))
      capacity = distribution_capacity(mode, o, size)
      delta = min(remaining, min(proposed, capacity))

      if delta > 0 do
        new_size =
          case mode do
            :grow -> size + delta
            :shrink -> size - delta
          end

        sizes = List.replace_at(sizes, i, new_size)

        apply_distribution(
          sizes,
          opts,
          remaining - delta,
          mode,
          rest,
          total_weight,
          distributed + delta
        )
      else
        apply_distribution(
          sizes,
          opts,
          remaining,
          mode,
          rest,
          total_weight,
          distributed
        )
      end
    else
      apply_distribution(
        sizes,
        opts,
        remaining,
        mode,
        rest,
        total_weight,
        distributed
      )
    end
  end

  defp eligible?(:grow, o, size), do: o.grow > 0 and size < o.max
  defp eligible?(:shrink, o, size), do: o.shrink > 0 and size > o.min

  defp distribution_weight(:grow, o, _size), do: o.grow
  defp distribution_weight(:shrink, o, size), do: o.shrink * max(1, size)

  defp distribution_capacity(:grow, o, size), do: o.max - size
  defp distribution_capacity(:shrink, o, size), do: size - o.min

  defp visible_entries(entries, env) do
    Enum.filter(entries, fn {_tree, o} ->
      if o.visible, do: o.visible.(env), else: true
    end)
  end

  defp allocate_hstack_widths(opts, available, gap) do
    intrinsic = Enum.map(opts, fn o -> o.basis || 0 end)
    allocate_stack_sizes(opts, intrinsic, available, gap)
  end

  def measure_height({:leaf, component}, width, env) do
    lines = Env.render_component(env, component, max(1, width))
    length(lines)
  end

  def measure_height({:vstack, gap, entries}, width, env) do
    visible = visible_entries(entries, env)
    opts = Enum.map(visible, fn {_tree, o} -> o end)
    trees = Enum.map(visible, fn {tree, _o} -> tree end)

    intrinsic =
      Enum.zip(trees, opts)
      |> Enum.map(fn {child, o} ->
        if o.basis do
          o.basis
        else
          measure_height(child, width, env)
        end
      end)

    sizes = allocate_stack_sizes(opts, intrinsic, nil, gap)
    Enum.sum(sizes) + max(0, length(opts) - 1) * gap
  end

  def measure_height({:hstack, gap, entries}, width, env) do
    visible = visible_entries(entries, env)
    opts = Enum.map(visible, fn {_tree, o} -> o end)
    trees = Enum.map(visible, fn {tree, _o} -> tree end)

    if trees == [] do
      0
    else
      widths = allocate_hstack_widths(opts, width, gap)

      heights =
        Enum.zip(widths, trees)
        |> Enum.map(fn {w, child} -> measure_height(child, max(1, w), env) end)

      Enum.max(heights)
    end
  end

  def measure_height({:scroll, child, _sv}, width, env) do
    measure_height(child, width, env)
  end

  def translate_box(%Box{} = b, delta_y) do
    rect = %{b.rect | y: b.rect.y + delta_y}

    %{
      b
      | rect: rect,
        children: Enum.map(b.children, &translate_box(&1, delta_y))
    }
  end

  def update_clips(%Box{} = b, parent_clip) do
    clip = intersect_rect(b.rect, parent_clip)

    %{
      b
      | clip: clip,
        children: Enum.map(b.children, &update_clips(&1, clip))
    }
  end

  def layout_tree({:leaf, component}, x, y, width, height, clip, bg, env) do
    safe_width = max(1, width)
    lines = Env.render_component(env, component, safe_width)

    allocated =
      case height do
        nil -> length(lines)
        h -> max(0, h)
      end

    line_offset =
      if length(lines) > allocated and allocated > 0 do
        case find_cursor_line(lines) do
          cursor_line
          when is_integer(cursor_line) and cursor_line >= allocated ->
            cursor_line - allocated + 1

          _ ->
            0
        end
      else
        0
      end

    rect = %Rect{x: x, y: y, width: safe_width, height: allocated}

    box = %Box{
      component: component,
      rect: rect,
      clip: intersect_rect(clip, rect),
      children: [],
      lines: lines,
      line_offset: line_offset,
      scroll_view: nil,
      bg: bg
    }

    {box, nil}
  end

  def layout_tree({:vstack, gap, entries}, x, y, width, height, clip, bg, env) do
    safe_width = max(1, width)
    visible = visible_entries(entries, env)
    opts = Enum.map(visible, fn {_tree, o} -> o end)
    trees = Enum.map(visible, fn {tree, _o} -> tree end)

    intrinsic =
      Enum.zip(trees, opts)
      |> Enum.map(fn {child, o} ->
        if o.basis do
          o.basis
        else
          measure_height(child, safe_width, env)
        end
      end)

    sizes = allocate_stack_sizes(opts, intrinsic, height, gap)
    natural_height = Enum.sum(sizes) + max(0, length(opts) - 1) * gap

    allocated =
      case height do
        nil -> natural_height
        h -> max(0, h)
      end

    rect = %Rect{x: x, y: y, width: safe_width, height: allocated}
    box_clip = intersect_rect(clip, rect)

    {children, _child_y, primary} =
      Enum.with_index(sizes)
      |> Enum.reduce({[], y, nil}, fn {size, i}, {acc, child_y, primary} ->
        {child_box, child_primary} =
          layout_tree(
            Enum.at(trees, i),
            x,
            child_y,
            safe_width,
            size,
            box_clip,
            Enum.at(opts, i).bg,
            env
          )

        {[child_box | acc], child_y + size + gap, primary || child_primary}
      end)

    box = %Box{
      component: nil,
      rect: rect,
      clip: box_clip,
      children: Enum.reverse(children),
      lines: nil,
      line_offset: 0,
      scroll_view: nil,
      bg: bg
    }

    {box, primary}
  end

  def layout_tree({:hstack, gap, entries}, x, y, width, height, clip, bg, env) do
    safe_width = max(1, width)
    visible = visible_entries(entries, env)
    opts = Enum.map(visible, fn {_tree, o} -> o end)
    trees = Enum.map(visible, fn {tree, _o} -> tree end)
    widths = allocate_hstack_widths(opts, safe_width, gap)

    rect_height =
      case height do
        nil -> 0
        h -> max(0, h)
      end

    rect = %Rect{x: x, y: y, width: safe_width, height: rect_height}
    box_clip = intersect_rect(clip, rect)

    {children, _child_x, primary} =
      Enum.with_index(widths)
      |> Enum.reduce({[], x, nil}, fn {child_width, i},
                                      {acc, child_x, primary} ->
        {child_box, child_primary} =
          layout_tree(
            Enum.at(trees, i),
            child_x,
            y,
            max(0, child_width),
            height,
            box_clip,
            Enum.at(opts, i).bg,
            env
          )

        {[child_box | acc], child_x + child_width + gap,
         primary || child_primary}
      end)

    children = Enum.reverse(children)

    natural_height =
      Enum.map(children, fn child -> child.rect.height end)
      |> Enum.max(fn -> 0 end)

    allocated =
      case height do
        nil -> natural_height
        h -> max(0, h)
      end

    rect = %{rect | height: allocated}
    box_clip = intersect_rect(clip, rect)
    children = Enum.map(children, fn child -> update_clips(child, box_clip) end)

    box = %Box{
      component: nil,
      rect: rect,
      clip: box_clip,
      children: children,
      lines: nil,
      line_offset: 0,
      scroll_view: nil,
      bg: bg
    }

    {box, primary}
  end

  def layout_tree({:scroll, child, sv}, x, y, width, height, clip, bg, env) do
    safe_width = max(1, width)
    state = Env.component_state(env, sv)
    previous_scroll_top = state.scroll_top

    {child_box, child_primary} =
      layout_tree(
        child,
        x,
        y - previous_scroll_top,
        safe_width,
        nil,
        clip,
        nil,
        env
      )

    content_height = child_box.rect.height

    viewport_height =
      case height do
        nil -> content_height
        h -> max(0, h)
      end

    state =
      ScrollView.update_layout_state(state, content_height, viewport_height)

    Env.update_component(env, sv, fn _old -> state end)

    child_box =
      translate_box(
        child_box,
        previous_scroll_top - state.scroll_top
      )

    primary = child_primary || sv

    rect = %Rect{x: x, y: y, width: safe_width, height: viewport_height}
    child_clip = intersect_rect(clip, rect)
    child_box = update_clips(child_box, child_clip)

    box = %Box{
      component: nil,
      rect: rect,
      clip: child_clip,
      children: [child_box],
      lines: nil,
      line_offset: 0,
      scroll_view: sv,
      bg: bg
    }

    {box, primary}
  end

  defp find_cursor_line(lines) do
    find_cursor_line_loop(lines, 0, length(lines))
  end

  defp find_cursor_line_loop(lines, i, n) when i < n do
    if String.contains?(Enum.at(lines, i), Tui.cursor_marker()) do
      i
    else
      find_cursor_line_loop(lines, i + 1, n)
    end
  end

  defp find_cursor_line_loop(_lines, _i, _n), do: nil

  def composite_line(base, overlay, start_col, overlay_width, total_width) do
    {overlay_text, overlay_w} =
      Utils.slice_with_width(overlay, 0, overlay_width, true)

    before_text = Utils.slice_by_column(base, 0, start_col, true)
    after_col = start_col + overlay_width

    after_text =
      if after_col < total_width do
        Utils.slice_by_column(base, after_col, total_width - after_col, true)
      else
        ""
      end

    before_pad = max(0, start_col - Utils.visible_width(before_text))
    overlay_pad = max(0, overlay_width - overlay_w)

    result =
      before_text <>
        String.duplicate(" ", before_pad) <>
        Tui.segment_reset() <>
        overlay_text <>
        String.duplicate(" ", overlay_pad) <>
        Tui.segment_reset() <>
        after_text

    if Utils.visible_width(result) <= total_width do
      result
    else
      Utils.slice_by_column(result, 0, total_width, true)
    end
  end

  def paint_box(%Box{} = b, screen, total_width) do
    screen = paint_bg(b, screen, total_width)
    screen = paint_lines(b, screen, total_width)

    Enum.reduce(b.children, screen, fn child, screen ->
      paint_box(child, screen, total_width)
    end)
  end

  defp paint_bg(%Box{bg: nil}, screen, _total_width), do: screen

  defp paint_bg(
         %Box{bg: bg_style, rect: rect, clip: clip},
         screen,
         total_width
       ) do
    first_row = max(max(rect.y, clip.y), 0)

    last_row =
      min(min(rect.y + rect.height, clip.y + clip.height), length(screen))

    if last_row > first_row do
      fill = Theme.paint_line(bg_style, rect.width, "")

      paint_rows(screen, first_row, last_row, fn _row, line ->
        composite_line(line, fill, rect.x, rect.width, total_width)
      end)
    else
      screen
    end
  end

  defp paint_lines(%Box{lines: nil}, screen, _total_width), do: screen

  defp paint_lines(
         %Box{
           lines: lines,
           line_offset: offset,
           rect: rect,
           clip: clip
         },
         screen,
         total_width
       ) do
    first_row = max(max(rect.y, clip.y), 0)

    last_row =
      min(min(rect.y + rect.height, clip.y + clip.height), length(screen))

    if last_row > first_row do
      paint_rows(screen, first_row, last_row, fn row, screen_line ->
        source_index = offset + row - rect.y

        if source_index >= 0 and source_index < length(lines) do
          line = Enum.at(lines, source_index)

          if rect.x == 0 and rect.width >= total_width and screen_line == "" do
            line
          else
            composite_line(screen_line, line, rect.x, rect.width, total_width)
          end
        else
          screen_line
        end
      end)
    else
      screen
    end
  end

  defp paint_rows(screen, row, last_row, fun) when row < last_row do
    screen
    |> List.replace_at(row, fun.(row, Enum.at(screen, row)))
    |> paint_rows(row + 1, last_row, fun)
  end

  defp paint_rows(screen, _row, _last_row, _fun), do: screen

  def render_layout_frame(tree, width, height, env) do
    safe_width = max(1, width)
    safe_height = max(1, height)
    clip = %Rect{x: 0, y: 0, width: safe_width, height: safe_height}

    {root, primary} =
      layout_tree(tree, 0, 0, safe_width, safe_height, clip, nil, env)

    lines = paint_box(root, List.duplicate("", safe_height), safe_width)

    %Frame{lines: lines, root: root, primary_scroll_view: primary}
  end
end
