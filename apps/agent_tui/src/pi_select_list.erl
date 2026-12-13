-module(pi_select_list).

-export([
    default_primary_column_width/0,
    primary_column_gap/0,
    min_description_width/0,
    init/0, init/1,
    new/4,
    set_items/2,
    set_filter/2,
    set_filter_state/2,
    set_selected_index/2,
    set_selected_index_state/2,
    set_on_select/2,
    set_on_cancel/2,
    set_on_selection_change/2,
    handle_input/3,
    render/3,
    get_selected_item/1,
    normalize_to_single_line/1
]).

-spec default_primary_column_width() -> pos_integer().
-spec primary_column_gap() -> non_neg_integer().
-spec min_description_width() -> pos_integer().
-spec init() -> map().
-spec init([{atom(), term()}]) -> map().
-spec new(pi_tui:tui(), [map()], pos_integer(), map()) ->
    pi_component:component().
-spec set_items(pi_component:component(), [map()]) -> ok.
-spec set_filter(pi_component:component(), binary()) -> ok.
-spec set_filter_state(map(), binary()) -> map().
-spec set_selected_index(pi_component:component(), integer()) -> ok.
-spec set_selected_index_state(map(), integer()) -> map().
-spec set_on_select(pi_component:component(), fun((map()) -> any()) | nil) ->
    ok.
-spec set_on_cancel(pi_component:component(), fun(() -> any()) | nil) -> ok.
-spec set_on_selection_change(
    pi_component:component(),
    fun((map()) -> any()) | nil
) -> ok.
-spec handle_input(map(), binary(), pi_env:env()) -> map().
-spec render(map(), integer(), pi_env:env()) -> {[binary()], map()}.
-spec get_selected_item(pi_component:component()) -> map() | nil.
-spec normalize_to_single_line(binary()) -> binary().

default_primary_column_width() -> 32.
primary_column_gap() -> 2.
min_description_width() -> 10.

init() ->
    init([]).

init(Opts) ->
    Items = opt(items, Opts, []),
    #{
        items => Items,
        filtered_items => Items,
        selected_index => 0,
        max_visible => opt(max_visible, Opts, 10),
        theme => fetch(theme, Opts),
        on_select => nil,
        on_cancel => nil,
        on_selection_change => nil
    }.

new(Tui, InitialItems, MaxVisible, Theme) ->
    pi_tui:register(
        Tui,
        ?MODULE,
        [{items, InitialItems}, {max_visible, MaxVisible}, {theme, Theme}]
    ).

set_items(Component, NewItems) ->
    pi_component:update(
        Component,
        fun(State) -> set_filter_state(State#{items := NewItems}, <<>>) end
    ).

set_filter(Component, Filter) ->
    pi_component:update(
        Component,
        fun(State) -> set_filter_state(State, Filter) end
    ).

set_filter_state(State, Filter) ->
    FilterLower = string:lowercase(Filter),
    Items = maps:get(items, State),
    Filtered =
        [
            Item
         || Item <- Items,
            starts_with(string:lowercase(maps:get(value, Item)), FilterLower)
        ],
    State#{filtered_items := Filtered, selected_index := 0}.

set_selected_index(Component, Index) ->
    pi_component:update(
        Component,
        fun(State) -> set_selected_index_state(State, Index) end
    ).

set_selected_index_state(State, Index) ->
    Count = length(maps:get(filtered_items, State)),
    State#{selected_index := max(0, min(Index, Count - 1))}.

set_on_select(Component, F) ->
    pi_component:update(Component, fun(S) -> S#{on_select := F} end).

set_on_cancel(Component, F) ->
    pi_component:update(Component, fun(S) -> S#{on_cancel := F} end).

set_on_selection_change(Component, F) ->
    pi_component:update(
        Component,
        fun(S) -> S#{on_selection_change := F} end
    ).

handle_input(State, KeyData, _Env) ->
    Filtered = maps:get(filtered_items, State),
    ItemCount = length(Filtered),
    Selected = maps:get(selected_index, State),
    PageIndex =
        pi_keybindings:get_select_page_index(
            KeyData, Selected, ItemCount, maps:get(max_visible, State)
        ),
    case pi_keybindings:matches(KeyData, <<"tui.select.up">>) of
        true ->
            Selected1 =
                case Selected =:= 0 of
                    true -> ItemCount - 1;
                    false -> Selected - 1
                end,
            State1 = State#{selected_index := Selected1},
            notify_selection_change(State1),
            State1;
        false ->
            case pi_keybindings:matches(KeyData, <<"tui.select.down">>) of
                true ->
                    Selected1 =
                        case Selected =:= ItemCount - 1 of
                            true -> 0;
                            false -> Selected + 1
                        end,
                    State1 = State#{selected_index := Selected1},
                    notify_selection_change(State1),
                    State1;
                false ->
                    handle_page(State, KeyData, PageIndex, ItemCount)
            end
    end.

handle_page(State, _KeyData, Index, _ItemCount) when is_integer(Index) ->
    Selected = maps:get(selected_index, State),
    case maps:get(filtered_items, State) =/= [] andalso Index =/= Selected of
        true ->
            State1 = State#{selected_index := Index},
            notify_selection_change(State1),
            State1;
        false ->
            State
    end;
handle_page(State, KeyData, nil, _ItemCount) ->
    case pi_keybindings:matches(KeyData, <<"tui.select.confirm">>) of
        true ->
            case
                item_at(
                    maps:get(filtered_items, State),
                    maps:get(selected_index, State)
                )
            of
                nil ->
                    State;
                Item ->
                    OnSelect = maps:get(on_select, State),
                    case is_function(OnSelect) of
                        true -> OnSelect(Item);
                        false -> ok
                    end,
                    State
            end;
        false ->
            case pi_keybindings:matches(KeyData, <<"tui.select.cancel">>) of
                true ->
                    OnCancel = maps:get(on_cancel, State),
                    case is_function(OnCancel) of
                        true -> OnCancel();
                        false -> ok
                    end,
                    State;
                false ->
                    State
            end
    end.

render(State, Width, _Env) ->
    Theme = maps:get(theme, State),
    case maps:get(filtered_items, State) of
        [] ->
            {
                [(maps:get(no_match, Theme))(<<"  No matching commands">>)],
                State
            };
        Filtered ->
            {StartIndex, EndIndex} = get_visible_range(State),
            Lines =
                [
                    render_item(State, item_at(Filtered, I), I, Width, 32)
                 || I <- lists:seq(StartIndex, EndIndex - 1)
                ],
            case StartIndex > 0 orelse EndIndex < length(Filtered) of
                true ->
                    ScrollText =
                        <<"  (",
                            (integer_to_binary(
                                maps:get(selected_index, State) + 1
                            ))/binary,
                            "/", (integer_to_binary(length(Filtered)))/binary,
                            ")">>,
                    ScrollLine =
                        (maps:get(scroll_info, Theme))(
                            pi_truncate:truncate_to_width(
                                ScrollText, Width - 2, [{ellipsis, <<>>}]
                            )
                        ),
                    {Lines ++ [ScrollLine], State};
                false ->
                    {Lines, State}
            end
    end.

get_selected_item(Component) ->
    State = pi_component:state(Component),
    item_at(maps:get(filtered_items, State), maps:get(selected_index, State)).

normalize_to_single_line(Text) ->
    T1 = binary:replace(Text, <<"\n">>, <<" ">>, [global]),
    T2 = binary:replace(T1, <<"\r">>, <<" ">>, [global]),
    string:trim(T2).

get_visible_range(State) ->
    ItemCount = length(maps:get(filtered_items, State)),
    MaxVisible = maps:get(max_visible, State),
    StartIndex =
        max(
            0,
            min(
                maps:get(selected_index, State) - (MaxVisible div 2),
                ItemCount - MaxVisible
            )
        ),
    EndIndex = min(StartIndex + MaxVisible, ItemCount),
    {StartIndex, EndIndex}.

render_item(State, Item, Index, Width, PrimaryColumnWidth) ->
    IsSelected = Index =:= maps:get(selected_index, State),
    Description = normalize_description(maps:get(description, Item)),
    Prefix =
        case IsSelected of
            true -> <<16#2192/utf8, " ">>;
            false -> <<"  ">>
        end,
    PrefixWidth = pi_utils:visible_width(Prefix),
    case
        with_description(
            State,
            Item,
            Description,
            IsSelected,
            Width,
            Prefix,
            PrefixWidth,
            PrimaryColumnWidth
        )
    of
        Line when is_binary(Line) ->
            Line;
        nil ->
            MaxWidth = Width - PrefixWidth - 2,
            TruncatedValue = truncate_primary(Item, MaxWidth),
            case IsSelected of
                true ->
                    (maps:get(selected_text, maps:get(theme, State)))(
                        <<Prefix/binary, TruncatedValue/binary>>
                    );
                false ->
                    <<Prefix/binary, TruncatedValue/binary>>
            end
    end.

normalize_description(nil) -> nil;
normalize_description(D) -> normalize_to_single_line(D).

with_description(
    _State, _Item, nil, _IsSelected, _Width, _Prefix, _PrefixWidth, _PCW
) ->
    nil;
with_description(
    _State, _Item, _Desc, _IsSelected, Width, _Prefix, _PrefixWidth, _PCW
) when
    Width =< 40
->
    nil;
with_description(
    State,
    Item,
    Description,
    IsSelected,
    Width,
    Prefix,
    PrefixWidth,
    PrimaryColumnWidth
) ->
    EffectivePrimaryColumnWidth = max(
        1, min(PrimaryColumnWidth, Width - PrefixWidth - 4)
    ),
    MaxPrimaryWidth = max(1, EffectivePrimaryColumnWidth - 2),
    TruncatedValue = truncate_primary(Item, MaxPrimaryWidth),
    TruncatedValueWidth = pi_utils:visible_width(TruncatedValue),
    Spacing = binary:copy(
        <<" ">>, max(1, EffectivePrimaryColumnWidth - TruncatedValueWidth)
    ),
    DescriptionStart = PrefixWidth + TruncatedValueWidth + byte_size(Spacing),
    RemainingWidth = Width - DescriptionStart - 2,
    case RemainingWidth =< 10 of
        true ->
            nil;
        false ->
            TruncatedDesc =
                pi_truncate:truncate_to_width(Description, RemainingWidth, [
                    {ellipsis, <<>>}
                ]),
            Theme = maps:get(theme, State),
            case IsSelected of
                true ->
                    (maps:get(selected_text, Theme))(
                        <<Prefix/binary, TruncatedValue/binary, Spacing/binary,
                            TruncatedDesc/binary>>
                    );
                false ->
                    DescText = (maps:get(description, Theme))(
                        <<Spacing/binary, TruncatedDesc/binary>>
                    ),
                    <<Prefix/binary, TruncatedValue/binary, DescText/binary>>
            end
    end.

truncate_primary(Item, MaxWidth) ->
    Value = get_display_value(Item),
    pi_truncate:truncate_to_width(Value, MaxWidth, [{ellipsis, <<>>}]).

get_display_value(Item) ->
    case maps:get(label, Item) of
        <<>> -> maps:get(value, Item);
        Label -> Label
    end.

notify_selection_change(State) ->
    case
        item_at(
            maps:get(filtered_items, State), maps:get(selected_index, State)
        )
    of
        nil ->
            ok;
        Item ->
            F = maps:get(on_selection_change, State),
            case is_function(F) of
                true -> F(Item);
                false -> ok
            end
    end.

item_at(_List, Index) when Index < 0 ->
    nil;
item_at([], _Index) ->
    nil;
item_at([H | _], 0) ->
    H;
item_at([_ | T], Index) ->
    item_at(T, Index - 1).

starts_with(Bin, Prefix) ->
    byte_size(Bin) >= byte_size(Prefix) andalso
        binary_part(Bin, 0, byte_size(Prefix)) =:= Prefix.

fetch(Key, Opts) ->
    case lists:keyfind(Key, 1, Opts) of
        {Key, Value} -> Value;
        false -> erlang:error({missing_option, Key})
    end.

opt(Key, Opts, Default) ->
    case lists:keyfind(Key, 1, Opts) of
        {Key, Value} -> Value;
        false -> Default
    end.
