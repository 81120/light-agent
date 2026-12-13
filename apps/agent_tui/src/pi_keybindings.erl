-module(pi_keybindings).

-export([bindings/0, matches/2, get_select_page_index/4]).

-spec bindings() -> [{binary(), [binary()]}].
-spec matches(binary(), binary()) -> boolean().
-spec get_select_page_index(
    binary(),
    non_neg_integer(),
    non_neg_integer(),
    pos_integer()
) -> non_neg_integer() | nil.

bindings() ->
    [
        {<<"tui.editor.cursorUp">>, [<<"up">>]},
        {<<"tui.editor.cursorDown">>, [<<"down">>]},
        {<<"tui.editor.cursorLeft">>, [<<"left">>, <<"ctrl+b">>]},
        {<<"tui.editor.cursorRight">>, [<<"right">>, <<"ctrl+f">>]},
        {<<"tui.editor.cursorWordLeft">>, [
            <<"alt+left">>, <<"ctrl+left">>, <<"alt+b">>
        ]},
        {<<"tui.editor.cursorWordRight">>, [
            <<"alt+right">>, <<"ctrl+right">>, <<"alt+f">>
        ]},
        {<<"tui.editor.cursorLineStart">>, [<<"home">>, <<"ctrl+a">>]},
        {<<"tui.editor.cursorLineEnd">>, [<<"end">>, <<"ctrl+e">>]},
        {<<"tui.editor.jumpForward">>, [<<"ctrl+]">>]},
        {<<"tui.editor.jumpBackward">>, [<<"ctrl+alt+]">>]},
        {<<"tui.editor.pageUp">>, [<<"pageup">>, <<"ctrl+pageup">>]},
        {<<"tui.editor.pageDown">>, [<<"pagedown">>, <<"ctrl+pagedown">>]},
        {<<"tui.editor.deleteCharBackward">>, [<<"backspace">>]},
        {<<"tui.editor.deleteCharForward">>, [<<"delete">>, <<"ctrl+d">>]},
        {<<"tui.editor.deleteWordBackward">>, [
            <<"ctrl+w">>, <<"alt+backspace">>
        ]},
        {<<"tui.editor.deleteWordForward">>, [<<"alt+d">>, <<"alt+delete">>]},
        {<<"tui.editor.deleteToLineStart">>, [<<"ctrl+u">>]},
        {<<"tui.editor.deleteToLineEnd">>, [<<"ctrl+k">>]},
        {<<"tui.input.newLine">>, [<<"shift+enter">>, <<"ctrl+j">>]},
        {<<"tui.input.submit">>, [<<"enter">>]},
        {<<"tui.input.copy">>, [<<"ctrl+c">>]},
        {<<"tui.select.up">>, [<<"up">>]},
        {<<"tui.select.down">>, [<<"down">>]},
        {<<"tui.select.pageUp">>, [<<"pageup">>]},
        {<<"tui.select.pageDown">>, [<<"pagedown">>]},
        {<<"tui.select.confirm">>, [<<"enter">>]},
        {<<"tui.select.cancel">>, [<<"escape">>, <<"ctrl+c">>]},
        {<<"tui.altScreen.pageUp">>, [<<"pageup">>]},
        {<<"tui.altScreen.pageDown">>, [<<"pagedown">>]},
        {<<"tui.altScreen.top">>, [<<"ctrl+home">>]},
        {<<"tui.altScreen.bottom">>, [<<"ctrl+end">>]}
    ].

matches(Data, Keybinding) ->
    case lists:keyfind(Keybinding, 1, bindings()) of
        {Keybinding, Keys} ->
            lists:any(fun(Key) -> pi_keys:matches_key(Data, Key) end, Keys);
        false ->
            false
    end.

get_select_page_index(Data, SelectedIndex, ItemCount, PageSize) ->
    case matches(Data, <<"tui.select.pageUp">>) of
        true ->
            max(0, min(ItemCount - 1, SelectedIndex - PageSize));
        false ->
            case matches(Data, <<"tui.select.pageDown">>) of
                true -> max(0, min(ItemCount - 1, SelectedIndex + PageSize));
                false -> nil
            end
    end.
