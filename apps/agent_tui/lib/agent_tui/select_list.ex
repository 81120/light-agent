defmodule AgentTui.SelectList do
  alias AgentTui.{Component, Keybindings, Tui, Utils}

  defmodule SelectItem do
    @enforce_keys [:value, :label, :description]
    defstruct [:value, :label, :description]
  end

  defmodule SelectListTheme do
    @enforce_keys [
      :selected_prefix,
      :selected_text,
      :description,
      :scroll_info,
      :no_match
    ]
    defstruct [
      :selected_prefix,
      :selected_text,
      :description,
      :scroll_info,
      :no_match
    ]
  end

  @default_primary_column_width 32
  @primary_column_gap 2
  @min_description_width 10

  def default_primary_column_width, do: @default_primary_column_width
  def primary_column_gap, do: @primary_column_gap
  def min_description_width, do: @min_description_width

  defstruct items: [],
            filtered_items: [],
            selected_index: 0,
            max_visible: 10,
            theme: nil,
            on_select: nil,
            on_cancel: nil,
            on_selection_change: nil

  def init(opts \\ []) do
    items = Keyword.get(opts, :items, [])

    %__MODULE__{
      items: items,
      filtered_items: items,
      max_visible: Keyword.get(opts, :max_visible, 10),
      theme: Keyword.fetch!(opts, :theme)
    }
  end

  def new(tui, initial_items, max_visible, theme) do
    Tui.register(tui, __MODULE__,
      items: initial_items,
      max_visible: max_visible,
      theme: theme
    )
  end

  def set_items(component, new_items) do
    Component.update(component, fn s ->
      set_filter_state(%{s | items: new_items}, "")
    end)
  end

  def set_filter(component, filter) do
    Component.update(component, &set_filter_state(&1, filter))
  end

  def set_filter_state(s, filter) do
    filter_lower = String.downcase(filter)

    filtered =
      Enum.filter(s.items, fn item ->
        String.starts_with?(String.downcase(item.value), filter_lower)
      end)

    %{s | filtered_items: filtered, selected_index: 0}
  end

  def set_selected_index(component, index) do
    Component.update(component, &set_selected_index_state(&1, index))
  end

  def set_selected_index_state(s, index) do
    count = length(s.filtered_items)
    %{s | selected_index: max(0, min(index, count - 1))}
  end

  def set_on_select(component, f),
    do: Component.update(component, &%{&1 | on_select: f})

  def set_on_cancel(component, f),
    do: Component.update(component, &%{&1 | on_cancel: f})

  def set_on_selection_change(component, f),
    do: Component.update(component, &%{&1 | on_selection_change: f})

  def handle_input(s, key_data, _env) do
    page_index =
      Keybindings.get_select_page_index(
        key_data,
        s.selected_index,
        length(s.filtered_items),
        s.max_visible
      )

    item_count = length(s.filtered_items)

    cond do
      Keybindings.matches(key_data, "tui.select.up") ->
        selected =
          if s.selected_index == 0,
            do: item_count - 1,
            else: s.selected_index - 1

        s = %{s | selected_index: selected}
        notify_selection_change(s)
        s

      Keybindings.matches(key_data, "tui.select.down") ->
        selected =
          if s.selected_index == item_count - 1,
            do: 0,
            else: s.selected_index + 1

        s = %{s | selected_index: selected}
        notify_selection_change(s)
        s

      true ->
        case page_index do
          index when is_integer(index) ->
            if item_count != 0 and index != s.selected_index do
              s = %{s | selected_index: index}
              notify_selection_change(s)
              s
            else
              s
            end

          nil ->
            cond do
              Keybindings.matches(key_data, "tui.select.confirm") ->
                case Enum.at(s.filtered_items, s.selected_index) do
                  %SelectItem{} = item ->
                    if is_function(s.on_select), do: s.on_select.(item)
                    s

                  nil ->
                    s
                end

              Keybindings.matches(key_data, "tui.select.cancel") ->
                if is_function(s.on_cancel), do: s.on_cancel.()
                s

              true ->
                s
            end
        end
    end
  end

  def render(s, width, _env) do
    theme = s.theme

    if s.filtered_items == [] do
      {[theme.no_match.("  No matching commands")], s}
    else
      primary_column_width = get_primary_column_width()
      {start_index, end_index} = get_visible_range(s)

      lines =
        start_index..(end_index - 1)
        |> Enum.map(fn i ->
          render_item(
            s,
            Enum.at(s.filtered_items, i),
            i,
            width,
            primary_column_width
          )
        end)

      lines =
        if start_index > 0 or end_index < length(s.filtered_items) do
          scroll_text =
            "  (#{s.selected_index + 1}/#{length(s.filtered_items)})"

          lines ++
            [
              theme.scroll_info.(
                Utils.truncate_to_width(scroll_text, width - 2, ellipsis: "")
              )
            ]
        else
          lines
        end

      {lines, s}
    end
  end

  def get_selected_item(component) do
    s = Component.state(component)
    Enum.at(s.filtered_items, s.selected_index)
  end

  def normalize_to_single_line(text) do
    String.replace(text, ["\n", "\r"], " ") |> String.trim()
  end

  defp get_visible_range(s) do
    item_count = length(s.filtered_items)

    start_index =
      max(
        0,
        min(
          s.selected_index - div(s.max_visible, 2),
          item_count - s.max_visible
        )
      )

    end_index = min(start_index + s.max_visible, item_count)
    {start_index, end_index}
  end

  defp render_item(s, item, index, width, primary_column_width) do
    is_selected = index == s.selected_index
    description = normalize_description(item.description)
    prefix = if is_selected, do: "→ ", else: "  "
    prefix_width = Utils.visible_width(prefix)

    case with_description(
           s,
           item,
           description,
           is_selected,
           width,
           prefix,
           prefix_width,
           primary_column_width
         ) do
      line when is_binary(line) ->
        line

      nil ->
        max_width = width - prefix_width - 2
        truncated_value = truncate_primary(item, max_width)

        if is_selected,
          do: s.theme.selected_text.(prefix <> truncated_value),
          else: prefix <> truncated_value
    end
  end

  defp normalize_description(nil), do: nil
  defp normalize_description(d), do: normalize_to_single_line(d)

  defp with_description(
         _s,
         _item,
         nil,
         _is_selected,
         _width,
         _prefix,
         _prefix_width,
         _pcw
       ) do
    nil
  end

  defp with_description(
         _s,
         _item,
         _desc,
         _is_selected,
         width,
         _prefix,
         _prefix_width,
         _pcw
       )
       when width <= 40 do
    nil
  end

  defp with_description(
         s,
         item,
         description,
         is_selected,
         width,
         prefix,
         prefix_width,
         primary_column_width
       ) do
    effective_primary_column_width =
      max(1, min(primary_column_width, width - prefix_width - 4))

    max_primary_width =
      max(1, effective_primary_column_width - @primary_column_gap)

    truncated_value = truncate_primary(item, max_primary_width)
    truncated_value_width = Utils.visible_width(truncated_value)

    spacing =
      String.duplicate(
        " ",
        max(1, effective_primary_column_width - truncated_value_width)
      )

    description_start =
      prefix_width + truncated_value_width + String.length(spacing)

    remaining_width = width - description_start - 2

    if remaining_width <= @min_description_width do
      nil
    else
      truncated_desc =
        Utils.truncate_to_width(description, remaining_width, ellipsis: "")

      if is_selected do
        s.theme.selected_text.(
          prefix <> truncated_value <> spacing <> truncated_desc
        )
      else
        desc_text = s.theme.description.(spacing <> truncated_desc)
        prefix <> truncated_value <> desc_text
      end
    end
  end

  defp get_primary_column_width, do: @default_primary_column_width

  defp truncate_primary(item, max_width) do
    item
    |> get_display_value()
    |> Utils.truncate_to_width(max_width, ellipsis: "")
  end

  defp get_display_value(item) do
    if item.label == "", do: item.value, else: item.label
  end

  defp notify_selection_change(s) do
    case Enum.at(s.filtered_items, s.selected_index) do
      %SelectItem{} = item ->
        if is_function(s.on_selection_change), do: s.on_selection_change.(item)

      nil ->
        :ok
    end
  end
end
