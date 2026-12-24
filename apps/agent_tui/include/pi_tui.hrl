-record(state, {
    module :: module(),
    terminal :: pid(),
    stopped = true :: boolean(),
    show_hardware_cursor = false :: boolean(),
    clear_on_shrink = false :: boolean(),
    full_redraw_count = 0 :: non_neg_integer(),
    render_scheduled = false :: boolean(),
    last_render_ns = 0 :: integer(),
    focused = nil :: pi_component:component() | nil,
    input_listeners =
        [] ::
            [
                {reference(), fun(
                    (binary()) -> consume | continue | {rewrite, binary()}
                )}
            ],
    on_debug = nil :: fun(() -> any()) | nil,
    components = #{} :: #{integer() => {module(), map()}},
    next_id = 1 :: pos_integer(),
    intervals = #{} :: #{integer() => {reference(), pos_integer()}},
    children = [] :: [pi_component:component()],
    previous_lines = [] :: [binary()],
    previous_width = 0 :: integer(),
    previous_height = 0 :: integer(),
    cursor_row = 0 :: non_neg_integer(),
    hardware_cursor_row = 0 :: non_neg_integer(),
    max_lines_rendered = 0 :: non_neg_integer(),
    previous_viewport_top = 0 :: non_neg_integer(),
    layout_tree = nil :: pi_layout:layout_node() | nil,
    alt_screen_active = false :: boolean(),
    previous_screen = [] :: [binary()],
    scroll_keys_enabled = true :: boolean(),
    primary_scroll_view = nil :: pi_component:component() | nil,
    default_style = nil :: binary() | nil
}).
