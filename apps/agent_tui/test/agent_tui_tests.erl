-module(agent_tui_tests).

-include_lib("eunit/include/eunit.hrl").
-include("pi_tui.hrl").

id(X) -> X.

env() ->
    pi_env:make(24, 80, #{}).

tui() ->
    {ok, Vt} = pi_virtual_terminal:start_link(80, 24),
    {ok, Tui} = pi_tui:start_link(Vt),
    Tui.

visible_width_test() ->
    ?assertEqual(5, pi_utils:visible_width(<<"hello">>)),
    ?assertEqual(5, pi_utils:visible_width(<<"héllo"/utf8>>)),
    ?assertEqual(4, pi_utils:visible_width(<<"你好"/utf8>>)),
    ?assertEqual(5, pi_utils:visible_width(<<"\e[31mhello\e[0m">>)),
    ?assertEqual(0, pi_utils:visible_width(<<>>)).

truncate_to_width_test() ->
    ?assertEqual(<<"hello">>, pi_truncate:truncate_to_width(<<"hello">>, 8)),
    ?assertEqual(<<"hello">>, pi_truncate:truncate_to_width(<<"hello">>, 5)),
    ?assertEqual(
        <<"hello   ">>,
        pi_truncate:truncate_to_width(<<"hello">>, 8, [{pad, true}])
    ),
    ?assertEqual(
        <<"   ">>, pi_truncate:truncate_to_width(<<>>, 3, [{pad, true}])
    ),
    ?assertEqual(
        <<"hello w\e[0m">>,
        pi_truncate:truncate_to_width(<<"hello world">>, 7, [{ellipsis, <<>>}])
    ),
    ?assertEqual(
        <<"你"/utf8, "\e[0m">>,
        pi_truncate:truncate_to_width(<<"你好"/utf8>>, 2, [{ellipsis, <<>>}])
    ).

graphemes_test() ->
    ?assertEqual([<<"a">>, <<"b">>], pi_utils:graphemes(<<"ab">>)),
    ?assertEqual([<<"h">>, <<"é"/utf8>>], pi_utils:graphemes(<<"hé"/utf8>>)),
    ?assertEqual(
        [<<"你"/utf8>>, <<"好"/utf8>>], pi_utils:graphemes(<<"你好"/utf8>>)
    ),
    ?assertEqual([], pi_utils:graphemes(<<>>)).

word_navigation_test() ->
    Text = <<"hello world">>,
    ?assertEqual(6, pi_word_navigation:find_word_backward(Text, 11)),
    ?assertEqual(0, pi_word_navigation:find_word_backward(Text, 6)),
    ?assertEqual(0, pi_word_navigation:find_word_backward(Text, 0)),
    ?assertEqual(5, pi_word_navigation:find_word_forward(Text, 0)),
    ?assertEqual(11, pi_word_navigation:find_word_forward(Text, 5)),
    ?assertEqual(11, pi_word_navigation:find_word_forward(Text, 11)).

keybindings_test() ->
    ?assert(pi_keybindings:matches(<<"\e[D">>, <<"tui.editor.cursorLeft">>)),
    ?assert(pi_keybindings:matches(<<2>>, <<"tui.editor.cursorLeft">>)),
    ?assert(pi_keybindings:matches(<<"\r">>, <<"tui.input.submit">>)),
    ?assert(pi_keybindings:matches(<<27>>, <<"tui.select.cancel">>)),
    ?assert(pi_keybindings:matches(<<3>>, <<"tui.input.copy">>)),
    ?assertNot(pi_keybindings:matches(<<"\r">>, <<"no.such.binding">>)),
    ?assertNot(pi_keybindings:matches(<<"\e[A">>, <<"tui.editor.cursorDown">>)),
    ?assertEqual(
        5, pi_keybindings:get_select_page_index(<<"\e[6~">>, 0, 10, 5)
    ),
    ?assertEqual(
        2, pi_keybindings:get_select_page_index(<<"\e[5~">>, 7, 10, 5)
    ),
    ?assertEqual(nil, pi_keybindings:get_select_page_index(<<"x">>, 0, 10, 5)).

keys_basics_test() ->
    Check = fun(Data, Key, Expected) ->
        ?assertEqual(Expected, pi_keys:matches_key(Data, Key))
    end,
    Check(<<27>>, <<"escape">>, true),
    Check(<<"\r">>, <<"enter">>, true),
    Check(<<"\t">>, <<"tab">>, true),
    Check(<<127>>, <<"backspace">>, true),
    Check(<<" ">>, <<"space">>, true),
    Check(<<"a">>, <<"a">>, true),
    Check(<<"A">>, <<"shift+a">>, true),
    Check(<<"\e[A">>, <<"up">>, true),
    Check(<<"\e[3~">>, <<"delete">>, true),
    Check(<<"\e[24~">>, <<"f12">>, true),
    Check(<<3>>, <<"ctrl+c">>, true),
    Check(<<"\ea">>, <<"alt+a">>, true),
    Check(<<"\e[1;5D">>, <<"ctrl+left">>, true),
    Check(<<"\e[Z">>, <<"shift+tab">>, true),
    Check(<<"\e[27;5;99~">>, <<"ctrl+c">>, true),
    Check(<<"\e[A">>, <<"down">>, false),
    Check(<<"b">>, <<"a">>, false).

keys_parse_test() ->
    ?assertEqual(<<"x">>, pi_keys:parse_key(<<"x">>)),
    ?assertEqual(<<"escape">>, pi_keys:parse_key(<<27>>)),
    ?assertEqual(<<"enter">>, pi_keys:parse_key(<<"\r">>)),
    ?assertEqual(<<"tab">>, pi_keys:parse_key(<<"\t">>)),
    ?assertEqual(<<"backspace">>, pi_keys:parse_key(<<127>>)),
    ?assertEqual(<<"ctrl+space">>, pi_keys:parse_key(<<0>>)),
    ?assertEqual(<<"ctrl+c">>, pi_keys:parse_key(<<3>>)),
    ?assertEqual(<<"up">>, pi_keys:parse_key(<<"\e[A">>)),
    ?assertEqual(nil, pi_keys:parse_key(<<>>)),
    #{pk_key := Key, pk_ctrl := Ctrl, pk_shift := Shift} =
        pi_keys:parse_key_id(<<"ctrl+shift+a">>),
    ?assertEqual(<<"a">>, Key),
    ?assert(Ctrl),
    ?assert(Shift),
    ?assertEqual(nil, pi_keys:parse_key_id(<<>>)).

stdin_buffer_test() ->
    Self = self(),
    OnData = fun(D) -> Self ! {data, D} end,
    OnPaste = fun(P) -> Self ! {paste, P} end,
    T0 = pi_stdin_buffer:create(OnData, OnPaste),
    T1 = pi_stdin_buffer:process(T0, <<"hello">>),
    ?assertEqual([<<"h">>, <<"e">>, <<"l">>, <<"l">>, <<"o">>], drain_data()),
    ?assertNot(pi_stdin_buffer:has_pending(T1)),
    T2 = pi_stdin_buffer:process(T0, <<"\e[">>),
    ?assert(pi_stdin_buffer:has_pending(T2)),
    ?assertEqual(sequence, pi_stdin_buffer:pending(T2)),
    ?assertEqual(<<"\e[">>, pi_stdin_buffer:get_buffer(T2)),
    _T3 = pi_stdin_buffer:process(T2, <<"1;5D">>),
    ?assertEqual([<<"\e[1;5D">>], drain_data()),
    T4 = pi_stdin_buffer:process(T0, <<"ab\e[200~pas">>),
    ?assertEqual([<<"a">>, <<"b">>], drain_data()),
    _T5 = pi_stdin_buffer:process(T4, <<"te\e[201~">>),
    ?assertEqual([<<"paste">>], drain_paste()),
    ?assertNot(pi_stdin_buffer:has_pending(T4)).

drain_data() ->
    receive
        {data, D} -> [D | drain_data()]
    after 0 -> []
    end.

drain_paste() ->
    receive
        {paste, P} -> [P | drain_paste()]
    after 0 -> []
    end.

scroll_view_test() ->
    S0 = pi_scroll_view:update_layout_state(pi_scroll_view:init(), 30, 10),
    ?assertEqual(20, maps:get(scroll_top, S0)),
    ?assert(maps:get(following_end, S0)),
    {S1, Moved} = pi_scroll_view:scroll_by_state(S0, -30),
    ?assertEqual(0, maps:get(scroll_top, S1)),
    ?assertEqual(-20, Moved),
    ?assertNot(maps:get(following_end, S1)),
    S2 = pi_scroll_view:update_layout_state(S1, 50, 10),
    ?assertEqual(0, maps:get(scroll_top, S2)),
    S3 = pi_scroll_view:scroll_to_state(S2, 5),
    ?assertEqual(5, maps:get(scroll_top, S3)),
    S4 = pi_scroll_view:scroll_to_end_state(S3),
    ?assertEqual(40, maps:get(scroll_top, S4)),
    S5 = pi_scroll_view:scroll_to_start_state(S4),
    ?assertEqual(0, maps:get(scroll_top, S5)).

markdown_test() ->
    Lines = pi_markdown_render:render_markdown(40, <<"# Hi\n\nhello world">>),
    Flat = iolist_to_binary(Lines),
    ?assertNotEqual(nomatch, binary:match(Flat, <<"Hi">>)),
    ?assertNotEqual(nomatch, binary:match(Flat, <<"hello world">>)),
    ?assertEqual(
        [<<"a">>, <<"b">>], pi_markdown_parse:split_table_row(<<"| a | b |">>)
    ),
    ?assertEqual(
        [<<"`a|b`">>, <<"c">>],
        pi_markdown_parse:split_table_row(<<"| `a|b` | c |">>)
    ),
    ?assert(
        pi_markdown_parse:is_table_delimiter_row(<<"| :--- | ---: | :---: |">>)
    ),
    ?assertNot(pi_markdown_parse:is_table_delimiter_row(<<"| text | --- |">>)).

virtual_terminal_test() ->
    {ok, Vt} = pi_virtual_terminal:start_link(80, 24),
    ?assertEqual(80, pi_virtual_terminal:columns(Vt)),
    ?assertEqual(24, pi_virtual_terminal:rows(Vt)),
    ?assertNot(pi_virtual_terminal:kitty_protocol_active(Vt)),
    pi_virtual_terminal:write(Vt, <<"hi">>),
    ?assertEqual(<<"hi">>, pi_virtual_terminal:get_output(Vt)),
    pi_virtual_terminal:clear_output(Vt),
    ?assertEqual(<<>>, pi_virtual_terminal:get_output(Vt)).

components_test() ->
    Tui = tui(),
    Spacer = pi_spacer:new(Tui, [{lines, 2}]),
    ?assertEqual([<<>>, <<>>], pi_component:render(Spacer, 20)),
    Text = pi_text:new(Tui, [
        {text_value, <<"hello">>}, {padding_x, 0}, {padding_y, 0}
    ]),
    TextLines = pi_component:render(Text, 20),
    ?assert(
        lists:any(
            fun(L) -> binary:match(L, <<"hello">>) =/= nomatch end, TextLines
        )
    ),
    Box = pi_box:new(Tui, [{padding_x, 0}, {padding_y, 0}]),
    pi_box:add_child(Box, Spacer),
    ?assertEqual(1, length(pi_box:children(Box))),
    _ = pi_component:render(Box, 20).

input_test() ->
    S0 = pi_input:init([]),
    S1 = pi_input:handle_input(S0, <<"abc">>, env()),
    ?assertEqual(<<"abc">>, maps:get(value, S1)),
    S2 = pi_input:handle_input(S1, <<127>>, env()),
    ?assertEqual(<<"ab">>, maps:get(value, S2)),
    S3 = pi_input:handle_input(S2, <<"X">>, env()),
    ?assertEqual(<<"abX">>, maps:get(value, S3)).

editor_test() ->
    Theme = #{border_color => fun id/1},
    S0 = pi_editor:init([{theme, Theme}]),
    S1 = pi_editor:set_text_state(S0, <<"abc">>),
    S2 = pi_editor:handle_input(S1, <<"d">>, env()),
    ?assertEqual(<<"abcd">>, pi_editor:get_text_state(S2)),
    S3 = pi_editor:handle_input(S2, <<127>>, env()),
    ?assertEqual(<<"abc">>, pi_editor:get_text_state(S3)),
    S4 = pi_editor:handle_input(S3, <<"\n">>, env()),
    ?assertEqual(<<"abc\n">>, pi_editor:get_text_state(S4)).

alt_screen_mouse_test() ->
    ?assertEqual(
        {64, true}, pi_tui_alt_screen:parse_sgr_mouse(<<"\e[<64;1;1M">>)
    ),
    ?assertEqual(
        {65, true}, pi_tui_alt_screen:parse_sgr_mouse(<<"\e[<65;1;1M">>)
    ),
    ?assertEqual(
        {0, true}, pi_tui_alt_screen:parse_legacy_mouse(<<"\e[M !!">>)
    ),
    ?assertEqual(nil, pi_tui_alt_screen:parse_mouse(<<"x">>)).

alt_screen_state_test() ->
    {ok, Vt} = pi_virtual_terminal:start_link(80, 24),
    {ok, Tui} = pi_tui:start_link(Vt, [{module, pi_tui_alt_screen}]),
    Leaf = pi_spacer:new(Tui, []),
    ok = pi_tui_alt_screen:set_default_style(Tui, <<"\e[38;2;1;2;3m">>),
    ok = pi_tui_alt_screen:set_layout_tree(Tui, {leaf, Leaf}),
    ok = pi_tui_alt_screen:set_scroll_keys_enabled(Tui, false),
    #state{
        default_style = Style,
        layout_tree = Tree,
        scroll_keys_enabled = Keys
    } = pi_tui:state(Tui),
    ?assertEqual(<<"\e[38;2;1;2;3m">>, Style),
    ?assertEqual({leaf, Leaf}, Tree),
    ?assertEqual(false, Keys).
