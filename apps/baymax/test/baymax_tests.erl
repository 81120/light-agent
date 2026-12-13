-module(baymax_tests).

-include_lib("eunit/include/eunit.hrl").

contains(Bin, Sub) ->
    binary:match(Bin, Sub) =/= nomatch.

starts_with(Bin, Prefix) ->
    byte_size(Bin) >= byte_size(Prefix) andalso
        binary_part(Bin, 0, byte_size(Prefix)) =:= Prefix.

fmt_duration_test() ->
    ?assertEqual(<<"0s">>, baymax_fmt:format_duration(0.0)),
    ?assertEqual(<<"5s">>, baymax_fmt:format_duration(5.0)),
    ?assertEqual(<<"59s">>, baymax_fmt:format_duration(59.4)),
    ?assertEqual(<<"2m 05s">>, baymax_fmt:format_duration(125.0)),
    ?assertEqual(<<"59m 59s">>, baymax_fmt:format_duration(3599.4)).

fmt_short_duration_test() ->
    ?assertEqual(<<"1.2s">>, baymax_fmt:format_short_duration(1.23)),
    ?assertEqual(<<"9.9s">>, baymax_fmt:format_short_duration(9.94)),
    ?assertEqual(<<"12s">>, baymax_fmt:format_short_duration(12.0)).

fmt_abbreviate_home_test() ->
    ?assertEqual(
        <<"/usr/local/bin">>, baymax_fmt:abbreviate_home(<<"/usr/local/bin">>)
    ),
    case os:getenv("HOME") of
        false ->
            ok;
        Home0 ->
            Home = list_to_binary(Home0),
            ?assertEqual(<<"~">>, baymax_fmt:abbreviate_home(Home)),
            ?assertEqual(
                <<"~/code">>,
                baymax_fmt:abbreviate_home(<<Home/binary, "/code">>)
            )
    end.

config_unset_test() ->
    ?assertEqual(
        nil, baymax_config:get_config([<<"BAYMAX_TEST_UNSET_VARIABLE">>])
    ).

web_search_format_test() ->
    Response = #{
        <<"query">> => <<"ocaml">>,
        <<"answer">> => <<"OCaml is a functional programming language.">>,
        <<"results">> => [
            #{
                <<"title">> => <<"OCaml.org">>,
                <<"url">> => <<"https://ocaml.org">>,
                <<"content">> => <<"The official OCaml website.">>
            },
            #{
                <<"title">> => <<"Reference manual">>,
                <<"url">> => <<"https://v2.ocaml.org/manual/">>,
                <<"content">> => <<"The OCaml reference manual.">>
            }
        ]
    },
    Text = baymax_web_search:format_response(Response),
    ?assert(
        contains(
            Text, <<"Answer: OCaml is a functional programming language.">>
        )
    ),
    ?assert(contains(Text, <<"1. OCaml.org">>)),
    ?assert(contains(Text, <<"https://ocaml.org">>)),
    ?assert(contains(Text, <<"2. Reference manual">>)),
    ?assertEqual(nil, baymax_web_search:format_response(<<"oops">>)),
    ?assertEqual(
        <<"(no results)">>,
        baymax_web_search:format_response(#{<<"results">> => []})
    ),
    Long = binary:copy(<<"x">>, 2000),
    Truncated = baymax_web_search:format_response(
        #{
            <<"results">> => [
                #{
                    <<"title">> => <<"t">>,
                    <<"url">> => <<"u">>,
                    <<"content">> => Long
                }
            ]
        }
    ),
    ?assert(contains(Truncated, <<"...">>)).

web_search_create_test() ->
    Tool = baymax_web_search:create(<<"tvly-test">>),
    ?assertEqual(<<"web_search">>, maps:get(name, Tool)).

app_escape_test() ->
    Aborts = fun(Data) -> baymax_app:escape_stops_agent(true, false, Data) end,
    Idle = fun(Data) -> baymax_app:escape_stops_agent(false, false, Data) end,
    Palette = fun(Data) -> baymax_app:escape_stops_agent(true, true, Data) end,
    ?assertEqual(true, Aborts(<<27>>)),
    ?assertEqual(false, Aborts(<<"a">>)),
    ?assertEqual(false, Idle(<<27>>)),
    ?assertEqual(false, Palette(<<27>>)).

palette_render_input_test() ->
    {ok, Vt} = pi_virtual_terminal:start_link(80, 24),
    {ok, Tui} = pi_tui:start_link(Vt),
    Items = [
        #{
            value => <<"/help">>,
            label => <<"/help">>,
            description => <<"show keyboard and command help">>
        },
        #{
            value => <<"/clear">>,
            label => <<"/clear">>,
            description => <<"clear the conversation">>
        },
        #{
            value => <<"/quit">>,
            label => <<"/quit">>,
            description => <<"quit baymax">>
        }
    ],
    Id = fun(X) -> X end,
    Theme = #{
        selected_prefix => Id,
        selected_text => Id,
        description => Id,
        scroll_info => Id,
        no_match => Id
    },
    Filter = pi_input:new(Tui),
    List = pi_select_list:new(Tui, Items, 5, Theme),
    Palette = baymax_palette_view:new(Tui, Filter, List),
    Lines = pi_component:render(Palette, 60),
    ?assertEqual(4, length(Lines)),
    ?assert(starts_with(lists:nth(2, Lines), <<"→ /help"/utf8>>)),
    pi_component:handle_input(Palette, <<"\e[B">>),
    ?assertEqual(<<"/clear">>, selected_value(List)),
    pi_component:handle_input(Palette, <<"/">>),
    pi_component:handle_input(Palette, <<"h">>),
    pi_component:handle_input(Palette, <<"e">>),
    ?assertEqual(<<"/he">>, pi_input:get_value(Filter)),
    ?assertEqual(<<"/help">>, selected_value(List)).

selected_value(List) ->
    case pi_select_list:get_selected_item(List) of
        Item when is_map(Item) -> maps:get(value, Item);
        nil -> nil
    end.

make_tui() ->
    {ok, Vt} = pi_virtual_terminal:start_link(80, 24),
    {ok, Tui} = pi_tui:start_link(Vt),
    Tui.

message() ->
    pi_message:assistant_text(<<>>, [{timestamp, 0.0}]).

plain(Children, Index) ->
    Lines = pi_component:render(lists:nth(Index + 1, Children), 60),
    [pi_ansi:strip_terminal_sequences(L) || L <- Lines].

transcript_thought_row_test() ->
    Tui = make_tui(),
    Scroll = pi_scroll_view:new(Tui),
    T0 = baymax_transcript:new(Tui, Scroll),
    Msg = message(),
    T1 = baymax_transcript:handle_event(
        T0, {message_update, Msg, {thinking_start, 0, false}}
    ),
    T2 = baymax_transcript:handle_event(
        T1, {message_update, Msg, {thinking_delta, 0, <<"hmm">>, false}}
    ),
    T3 = baymax_transcript:handle_event(
        T2, {message_update, Msg, {thinking_end, 0, <<"hmm">>, false}}
    ),
    T4 = baymax_transcript:handle_event(
        T3, {message_update, Msg, {text_delta, 0, <<"hello">>, false}}
    ),
    Children = pi_box:children(baymax_transcript:container(T4)),
    ?assertEqual(6, length(Children)),
    Thought = plain(Children, 2),
    Body = plain(Children, 3),
    Margin = plain(Children, 4),
    Block = plain(Children, 5),
    ?assert(lists:any(fun(L) -> contains(L, <<"Thought">>) end, Thought)),
    ?assert(lists:any(fun(L) -> contains(L, <<"hmm">>) end, Body)),
    ?assert(lists:all(fun(L) -> L =:= <<>> end, Margin)),
    ?assert(lists:any(fun(L) -> starts_with(L, <<"▌"/utf8>>) end, Block)),
    ?assert(lists:any(fun(L) -> contains(L, <<"hello">>) end, Block)).

transcript_add_aborted_test() ->
    Tui = make_tui(),
    Scroll = pi_scroll_view:new(Tui),
    T0 = baymax_transcript:new(Tui, Scroll),
    T1 = baymax_transcript:add_aborted(T0),
    Children = pi_box:children(baymax_transcript:container(T1)),
    ?assertEqual(3, length(Children)),
    Lines = plain(Children, 2),
    ?assert(lists:any(fun(L) -> starts_with(L, <<"▌"/utf8>>) end, Lines)),
    ?assert(lists:any(fun(L) -> contains(L, <<"aborted">>) end, Lines)).
