-module(pi_keys).

-export([matches_key/2, parse_key/1, parse_key_id/1, decode_printable_key/1]).

-spec matches_key(binary(), binary()) -> boolean().
-spec parse_key(binary()) -> binary() | nil.
-spec parse_key_id(binary()) -> map() | nil.
-spec decode_printable_key(binary()) -> binary() | nil.

-define(MOD_SHIFT, 1).
-define(MOD_ALT, 2).
-define(MOD_CTRL, 4).
-define(MOD_SUPER, 8).
-define(LOCK_MASK, 192).
-define(CP_ESCAPE, 27).
-define(CP_TAB, 9).
-define(CP_ENTER, 13).
-define(CP_SPACE, 32).
-define(CP_BACKSPACE, 127).
-define(CP_KP_ENTER, 57414).
-define(CP_UP, -1).
-define(CP_DOWN, -2).
-define(CP_RIGHT, -3).
-define(CP_LEFT, -4).
-define(CP_DELETE, -10).
-define(CP_INSERT, -11).
-define(CP_PAGE_UP, -12).
-define(CP_PAGE_DOWN, -13).
-define(CP_HOME, -14).
-define(CP_END, -15).
-define(CP_F1, -21).
-define(CP_F2, -22).
-define(CP_F3, -23).
-define(CP_F4, -24).
-define(CP_F5, -25).
-define(CP_F6, -26).
-define(CP_F7, -27).
-define(CP_F8, -28).
-define(CP_F9, -29).
-define(CP_F10, -30).
-define(CP_F11, -31).
-define(CP_F12, -32).
-define(SYMBOL_KEYS, <<"`-=\\[];',./!@#$%^&*()_+|~{}:<>?">>).
-define(SHIFTED_SYMBOL_KEYS, <<"~!@#$%^&*()_+|{}:<>?">>).

normalize_shifted_letter_identity_codepoint(Codepoint, Modifier) ->
    EffectiveModifier = Modifier band bnot (?LOCK_MASK),
    case
        (EffectiveModifier band ?MOD_SHIFT) =/= 0 andalso
            Codepoint >= 65 andalso Codepoint =< 90
    of
        true -> Codepoint + 32;
        false -> Codepoint
    end.

get_logical_shifted_symbol_candidate(Codepoint, Modifier, AllowedSymbols) ->
    case Modifier band ?MOD_SHIFT of
        0 ->
            nil;
        _ ->
            case Codepoint < 0 orelse Codepoint > 255 of
                true ->
                    nil;
                false ->
                    case binary:match(AllowedSymbols, <<Codepoint>>) of
                        nomatch ->
                            nil;
                        _ ->
                            #{
                                ss_codepoint => Codepoint,
                                ss_modifier => Modifier band bnot (?MOD_SHIFT)
                            }
                    end
            end
    end.

raw_ctrl_char(<<C, _/binary>>) when
    C >= $a, C =< $z; C =:= $[; C =:= $\\; C =:= $]; C =:= $_
->
    {ok, <<(C band 16#1F)>>};
raw_ctrl_char(<<$-, _/binary>>) ->
    {ok, <<31>>};
raw_ctrl_char(_) ->
    error.

is_windows_terminal_session() ->
    case os:getenv("WT_SESSION") of
        false ->
            false;
        _ ->
            not is_list(os:getenv("SSH_CONNECTION")) andalso
                not is_list(os:getenv("SSH_CLIENT")) andalso
                not is_list(os:getenv("SSH_TTY"))
    end.

matches_raw_backspace(<<16#7F>>, ExpectedModifier) ->
    ExpectedModifier =:= 0;
matches_raw_backspace(<<16#08>>, ExpectedModifier) ->
    case is_windows_terminal_session() of
        true -> ExpectedModifier =:= ?MOD_CTRL;
        false -> ExpectedModifier =:= 0
    end;
matches_raw_backspace(_, _) ->
    false.

prepend_modifiers(KeyName, Modifier) ->
    EffectiveMod = Modifier band bnot (?LOCK_MASK),
    SupportedMask = ?MOD_SHIFT bor ?MOD_CTRL bor ?MOD_ALT bor ?MOD_SUPER,
    case (EffectiveMod band bnot (SupportedMask)) =/= 0 of
        true ->
            nil;
        false ->
            Shift =
                case (EffectiveMod band ?MOD_SHIFT) =/= 0 of
                    true -> <<"shift+">>;
                    false -> <<>>
                end,
            Ctrl =
                case (EffectiveMod band ?MOD_CTRL) =/= 0 of
                    true -> <<"ctrl+">>;
                    false -> <<>>
                end,
            Alt =
                case (EffectiveMod band ?MOD_ALT) =/= 0 of
                    true -> <<"alt+">>;
                    false -> <<>>
                end,
            Sup =
                case (EffectiveMod band ?MOD_SUPER) =/= 0 of
                    true -> <<"super+">>;
                    false -> <<>>
                end,
            <<Shift/binary, Ctrl/binary, Alt/binary, Sup/binary,
                KeyName/binary>>
    end.

parse_key_id(KeyId) ->
    strip_modifiers(string:lowercase(KeyId), false, false, false, false).

strip_modifiers(<<"shift+", _Rest/binary>>, _Ctrl, true, _Alt, _Sup) ->
    nil;
strip_modifiers(<<"shift+", Rest/binary>>, Ctrl, false, Alt, Sup) ->
    strip_modifiers(Rest, Ctrl, true, Alt, Sup);
strip_modifiers(<<"alt+", _Rest/binary>>, _Ctrl, _Shift, true, _Sup) ->
    nil;
strip_modifiers(<<"alt+", Rest/binary>>, Ctrl, Shift, false, Sup) ->
    strip_modifiers(Rest, Ctrl, Shift, true, Sup);
strip_modifiers(<<"ctrl+", _Rest/binary>>, true, _Shift, _Alt, _Sup) ->
    nil;
strip_modifiers(<<"ctrl+", Rest/binary>>, false, Shift, Alt, Sup) ->
    strip_modifiers(Rest, true, Shift, Alt, Sup);
strip_modifiers(<<"super+", _Rest/binary>>, _Ctrl, _Shift, _Alt, true) ->
    nil;
strip_modifiers(<<"super+", Rest/binary>>, Ctrl, Shift, Alt, false) ->
    strip_modifiers(Rest, Ctrl, Shift, Alt, true);
strip_modifiers(<<>>, _Ctrl, _Shift, _Alt, _Sup) ->
    nil;
strip_modifiers(Key, Ctrl, Shift, Alt, Sup) ->
    case binary:match(Key, <<"+">>) =/= nomatch andalso Key =/= <<"+">> of
        true ->
            nil;
        false ->
            #{
                pk_key => Key,
                pk_ctrl => Ctrl,
                pk_shift => Shift,
                pk_alt => Alt,
                pk_super => Sup
            }
    end.

functional_codepoint_of_key(<<"f1">>) -> ?CP_F1;
functional_codepoint_of_key(<<"f2">>) -> ?CP_F2;
functional_codepoint_of_key(<<"f3">>) -> ?CP_F3;
functional_codepoint_of_key(<<"f4">>) -> ?CP_F4;
functional_codepoint_of_key(<<"f5">>) -> ?CP_F5;
functional_codepoint_of_key(<<"f6">>) -> ?CP_F6;
functional_codepoint_of_key(<<"f7">>) -> ?CP_F7;
functional_codepoint_of_key(<<"f8">>) -> ?CP_F8;
functional_codepoint_of_key(<<"f9">>) -> ?CP_F9;
functional_codepoint_of_key(<<"f10">>) -> ?CP_F10;
functional_codepoint_of_key(<<"f11">>) -> ?CP_F11;
functional_codepoint_of_key(<<"f12">>) -> ?CP_F12;
functional_codepoint_of_key(_) -> 0.

matches_csi_sequence(Data, ExpectedCodepoint, ExpectedModifier) ->
    case pi_keys_csi:parse_csi_modifier_sequence(Data) of
        nil ->
            false;
        #{codepoint := Codepoint, modifier := Modifier} ->
            ActualMod = Modifier band bnot (?LOCK_MASK),
            ExpectedMod = ExpectedModifier band bnot (?LOCK_MASK),
            NormalizedCp = normalize_shifted_letter_identity_codepoint(
                Codepoint, Modifier
            ),
            NormalizedExpected = normalize_shifted_letter_identity_codepoint(
                ExpectedCodepoint, ExpectedModifier
            ),
            ActualMod =:= ExpectedMod andalso
                NormalizedCp =:= NormalizedExpected
    end.

matches_modify_other_keys(Data, ExpectedKeycode, ExpectedModifier) ->
    case pi_keys_csi:parse_modify_other_keys_sequence(Data) of
        #{codepoint := Codepoint, modifier := Modifier} ->
            Codepoint =:= ExpectedKeycode andalso Modifier =:= ExpectedModifier;
        nil ->
            false
    end.

matches_printable_modify_other_keys(Data, ExpectedKeycode, ExpectedModifier) ->
    case pi_keys_csi:parse_modify_other_keys_sequence(Data) of
        nil ->
            false;
        #{codepoint := Codepoint, modifier := Modifier} ->
            PhysicalMatch =
                Modifier =:= ExpectedModifier andalso
                    normalize_shifted_letter_identity_codepoint(
                        Codepoint, Modifier
                    ) =:=
                        normalize_shifted_letter_identity_codepoint(
                            ExpectedKeycode, ExpectedModifier
                        ),
            case PhysicalMatch of
                true ->
                    true;
                false ->
                    case
                        get_logical_shifted_symbol_candidate(
                            Codepoint, Modifier, ?SHIFTED_SYMBOL_KEYS
                        )
                    of
                        #{ss_codepoint := SsCp, ss_modifier := SsMod} ->
                            SsMod =:= ExpectedModifier andalso
                                SsCp =:= ExpectedKeycode;
                        nil ->
                            false
                    end
            end
    end.

matches_single_char(Data, Key, Modifier) ->
    C = binary:at(Key, 0),
    Codepoint = C,
    RawCtrl = raw_ctrl_char(Key),
    IsLetter = C >= $a andalso C =< $z,
    IsDigit = C >= $0 andalso C =< $9,
    IsSymbol = binary:match(?SYMBOL_KEYS, <<C>>) =/= nomatch,
    CsiOrPrintable = fun(ModBits) ->
        matches_csi_sequence(Data, Codepoint, ModBits) orelse
            matches_printable_modify_other_keys(Data, Codepoint, ModBits)
    end,
    CtrlAltLegacy =
        case Modifier =:= ?MOD_CTRL + ?MOD_ALT of
            true ->
                case RawCtrl of
                    {ok, Rc} -> Data =:= <<27, Rc/binary>>;
                    error -> false
                end;
            false ->
                false
        end,
    case true of
        _ when CtrlAltLegacy ->
            true;
        _ when
            Modifier =:= ?MOD_ALT andalso
                (IsLetter orelse IsDigit orelse IsSymbol) andalso
                Data =:= <<27, Key/binary>>
        ->
            true;
        _ when Modifier =:= ?MOD_CTRL ->
            case RawCtrl of
                {ok, Rc2} -> Data =:= Rc2 orelse CsiOrPrintable(?MOD_CTRL);
                error -> CsiOrPrintable(?MOD_CTRL)
            end;
        _ when Modifier =:= ?MOD_SHIFT + ?MOD_CTRL ->
            CsiOrPrintable(?MOD_SHIFT + ?MOD_CTRL);
        _ when Modifier =:= ?MOD_SHIFT ->
            case IsLetter andalso Data =:= <<(Codepoint - 32)>> of
                true -> true;
                false -> CsiOrPrintable(?MOD_SHIFT)
            end;
        _ when Modifier =/= 0 ->
            CsiOrPrintable(Modifier);
        _ ->
            Data =:= Key orelse CsiOrPrintable(0)
    end.

matches_key(Data, KeyId) ->
    case parse_key_id(KeyId) of
        nil ->
            false;
        #{
            pk_key := Key,
            pk_ctrl := Ctrl,
            pk_shift := Shift,
            pk_alt := Alt,
            pk_super := Sup
        } ->
            Modifier =
                (case Shift of
                    true -> ?MOD_SHIFT;
                    false -> 0
                end) +
                    (case Alt of
                        true -> ?MOD_ALT;
                        false -> 0
                    end) +
                    (case Ctrl of
                        true -> ?MOD_CTRL;
                        false -> 0
                    end) +
                    (case Sup of
                        true -> ?MOD_SUPER;
                        false -> 0
                    end),
            match_named(Data, Key, Modifier)
    end.

match_named(Data, Key, Modifier) ->
    case Key of
        <<"escape">> ->
            match_escape(Data, Modifier);
        <<"esc">> ->
            match_escape(Data, Modifier);
        <<"space">> ->
            match_space(Data, Modifier);
        <<"tab">> ->
            match_tab(Data, Modifier);
        <<"enter">> ->
            match_enter(Data, Modifier);
        <<"return">> ->
            match_enter(Data, Modifier);
        <<"backspace">> ->
            match_backspace(Data, Modifier);
        <<"insert">> ->
            match_nav(Data, Modifier, insert);
        <<"delete">> ->
            match_nav(Data, Modifier, delete);
        <<"clear">> ->
            match_clear(Data, Modifier);
        <<"home">> ->
            match_nav(Data, Modifier, home);
        <<"end">> ->
            match_nav(Data, Modifier, end_key);
        <<"pageup">> ->
            match_nav(Data, Modifier, pageup);
        <<"pagedown">> ->
            match_nav(Data, Modifier, pagedown);
        <<"up">> ->
            match_arrow(Data, Modifier, up);
        <<"down">> ->
            match_arrow(Data, Modifier, down);
        <<"left">> ->
            match_arrow(Data, Modifier, left);
        <<"right">> ->
            match_arrow(Data, Modifier, right);
        _ ->
            case is_fkey(Key) of
                true -> match_fkey(Data, Modifier, Key);
                false -> match_default(Data, Key, Modifier)
            end
    end.

match_escape(Data, Modifier) ->
    Modifier =:= 0 andalso
        (Data =:= <<27>> orelse matches_csi_sequence(Data, ?CP_ESCAPE, 0) orelse
            matches_modify_other_keys(Data, ?CP_ESCAPE, 0)).

match_space(Data, Modifier) ->
    case true of
        _ when Modifier =:= ?MOD_CTRL andalso Data =:= <<0>> ->
            true;
        _ when Modifier =:= ?MOD_ALT andalso Data =:= <<27, " ">> ->
            true;
        _ when Modifier =:= 0 ->
            Data =:= <<" ">> orelse matches_csi_sequence(Data, ?CP_SPACE, 0) orelse
                matches_modify_other_keys(Data, ?CP_SPACE, 0);
        _ ->
            matches_csi_sequence(Data, ?CP_SPACE, Modifier) orelse
                matches_modify_other_keys(Data, ?CP_SPACE, Modifier)
    end.

match_tab(Data, Modifier) ->
    case true of
        _ when Modifier =:= ?MOD_SHIFT ->
            Data =:= <<"\e[Z">> orelse
                matches_csi_sequence(Data, ?CP_TAB, ?MOD_SHIFT) orelse
                matches_modify_other_keys(Data, ?CP_TAB, ?MOD_SHIFT);
        _ when Modifier =:= 0 ->
            Data =:= <<"\t">> orelse matches_csi_sequence(Data, ?CP_TAB, 0);
        _ ->
            matches_csi_sequence(Data, ?CP_TAB, Modifier) orelse
                matches_modify_other_keys(Data, ?CP_TAB, Modifier)
    end.

match_enter(Data, Modifier) ->
    case true of
        _ when Modifier =:= ?MOD_SHIFT ->
            matches_csi_sequence(Data, ?CP_ENTER, ?MOD_SHIFT) orelse
                matches_csi_sequence(Data, ?CP_KP_ENTER, ?MOD_SHIFT) orelse
                matches_modify_other_keys(Data, ?CP_ENTER, ?MOD_SHIFT);
        _ when Modifier =:= ?MOD_ALT ->
            matches_csi_sequence(Data, ?CP_ENTER, ?MOD_ALT) orelse
                matches_csi_sequence(Data, ?CP_KP_ENTER, ?MOD_ALT) orelse
                matches_modify_other_keys(Data, ?CP_ENTER, ?MOD_ALT) orelse
                Data =:= <<"\e\r">>;
        _ when Modifier =:= 0 ->
            Data =:= <<"\r">> orelse Data =:= <<"\n">> orelse
                Data =:= <<"\eOM">> orelse
                matches_csi_sequence(Data, ?CP_ENTER, 0) orelse
                matches_csi_sequence(Data, ?CP_KP_ENTER, 0);
        _ ->
            matches_csi_sequence(Data, ?CP_ENTER, Modifier) orelse
                matches_csi_sequence(Data, ?CP_KP_ENTER, Modifier) orelse
                matches_modify_other_keys(Data, ?CP_ENTER, Modifier)
    end.

match_backspace(Data, Modifier) ->
    case true of
        _ when Modifier =:= ?MOD_ALT ->
            Data =:= <<"\e\x7f">> orelse Data =:= <<"\e\b">> orelse
                matches_csi_sequence(Data, ?CP_BACKSPACE, ?MOD_ALT) orelse
                matches_modify_other_keys(Data, ?CP_BACKSPACE, ?MOD_ALT);
        _ when Modifier =:= ?MOD_CTRL ->
            matches_raw_backspace(Data, ?MOD_CTRL) orelse
                matches_csi_sequence(Data, ?CP_BACKSPACE, ?MOD_CTRL) orelse
                matches_modify_other_keys(Data, ?CP_BACKSPACE, ?MOD_CTRL);
        _ when Modifier =:= 0 ->
            matches_raw_backspace(Data, 0) orelse
                matches_csi_sequence(Data, ?CP_BACKSPACE, 0) orelse
                matches_modify_other_keys(Data, ?CP_BACKSPACE, 0);
        _ ->
            matches_csi_sequence(Data, ?CP_BACKSPACE, Modifier) orelse
                matches_modify_other_keys(Data, ?CP_BACKSPACE, Modifier)
    end.

match_nav(Data, 0, Which) ->
    {LegacyKey, Cp} = nav_info(Which),
    pi_keys_sequences:matches_legacy_sequence(
        Data, pi_keys_sequences:legacy_key_sequences(LegacyKey)
    ) orelse
        matches_csi_sequence(Data, Cp, 0);
match_nav(Data, Modifier, Which) ->
    {LegacyKey, Cp} = nav_info(Which),
    pi_keys_sequences:matches_legacy_modifier_sequence(
        Data, LegacyKey, Modifier
    ) orelse
        matches_csi_sequence(Data, Cp, Modifier).

nav_info(insert) -> {<<"insert">>, ?CP_INSERT};
nav_info(delete) -> {<<"delete">>, ?CP_DELETE};
nav_info(home) -> {<<"home">>, ?CP_HOME};
nav_info(end_key) -> {<<"end">>, ?CP_END};
nav_info(pageup) -> {<<"pageUp">>, ?CP_PAGE_UP};
nav_info(pagedown) -> {<<"pageDown">>, ?CP_PAGE_DOWN}.

match_clear(Data, 0) ->
    pi_keys_sequences:matches_legacy_sequence(
        Data, pi_keys_sequences:legacy_key_sequences(<<"clear">>)
    );
match_clear(Data, Modifier) ->
    pi_keys_sequences:matches_legacy_modifier_sequence(
        Data, <<"clear">>, Modifier
    ).

match_arrow(Data, Modifier, Which) ->
    {Key, Cp} = arrow_info(Which),
    case true of
        _ when Modifier =:= ?MOD_ALT ->
            alt_arrow(Data, Which) orelse
                matches_csi_sequence(Data, Cp, ?MOD_ALT);
        _ when Modifier =:= ?MOD_CTRL ->
            ctrl_arrow(Data, Which) orelse
                pi_keys_sequences:matches_legacy_modifier_sequence(
                    Data, Key, ?MOD_CTRL
                ) orelse
                matches_csi_sequence(Data, Cp, ?MOD_CTRL);
        _ when Modifier =:= 0 ->
            pi_keys_sequences:matches_legacy_sequence(
                Data, pi_keys_sequences:legacy_key_sequences(Key)
            ) orelse
                matches_csi_sequence(Data, Cp, 0);
        _ ->
            pi_keys_sequences:matches_legacy_modifier_sequence(
                Data, Key, Modifier
            ) orelse
                matches_csi_sequence(Data, Cp, Modifier)
    end.

arrow_info(up) -> {<<"up">>, ?CP_UP};
arrow_info(down) -> {<<"down">>, ?CP_DOWN};
arrow_info(left) -> {<<"left">>, ?CP_LEFT};
arrow_info(right) -> {<<"right">>, ?CP_RIGHT}.

alt_arrow(Data, up) ->
    Data =:= <<"\ep">>;
alt_arrow(Data, down) ->
    Data =:= <<"\en">>;
alt_arrow(Data, left) ->
    Data =:= <<"\e[1;3D">> orelse Data =:= <<"\eB">> orelse Data =:= <<"\eb">>;
alt_arrow(Data, right) ->
    Data =:= <<"\e[1;3C">> orelse Data =:= <<"\eF">> orelse Data =:= <<"\ef">>.

ctrl_arrow(Data, left) -> Data =:= <<"\e[1;5D">>;
ctrl_arrow(Data, right) -> Data =:= <<"\e[1;5C">>;
ctrl_arrow(_Data, _Which) -> false.

is_fkey(Key) -> lists:member(Key, fkeys()).

fkeys() ->
    [
        <<"f1">>,
        <<"f2">>,
        <<"f3">>,
        <<"f4">>,
        <<"f5">>,
        <<"f6">>,
        <<"f7">>,
        <<"f8">>,
        <<"f9">>,
        <<"f10">>,
        <<"f11">>,
        <<"f12">>
    ].

match_fkey(Data, 0, Key) ->
    pi_keys_sequences:matches_legacy_sequence(
        Data, pi_keys_sequences:legacy_key_sequences(Key)
    );
match_fkey(Data, Modifier, Key) ->
    matches_csi_sequence(Data, functional_codepoint_of_key(Key), Modifier).

match_default(Data, Key, Modifier) ->
    case byte_size(Key) =:= 1 of
        false ->
            false;
        true ->
            C = binary:at(Key, 0),
            case
                (C >= $a andalso C =< $z) orelse (C >= $0 andalso C =< $9) orelse
                    binary:match(?SYMBOL_KEYS, <<C>>) =/= nomatch
            of
                true -> matches_single_char(Data, Key, Modifier);
                false -> false
            end
    end.

parse_key(Data) ->
    case pi_keys_csi:parse_csi_modifier_sequence(Data) of
        #{codepoint := Codepoint, modifier := Modifier} ->
            format_parsed_key(Codepoint, Modifier);
        nil ->
            case pi_keys_csi:parse_modify_other_keys_sequence(Data) of
                #{codepoint := Codepoint2, modifier := Modifier2} ->
                    format_parsed_key(Codepoint2, Modifier2);
                nil ->
                    parse_key_fallback(Data)
            end
    end.

format_parsed_key(Codepoint, Modifier) ->
    IdentityCp = normalize_shifted_letter_identity_codepoint(
        Codepoint, Modifier
    ),
    IsKnownSymbol =
        IdentityCp >= 0 andalso IdentityCp =< 255 andalso
            binary:match(?SYMBOL_KEYS, <<IdentityCp>>) =/= nomatch,
    case parsed_key_name(IdentityCp, IsKnownSymbol) of
        nil -> nil;
        Name -> prepend_modifiers(Name, Modifier)
    end.

parsed_key_name(IdentityCp, IsKnownSymbol) ->
    case true of
        _ when IdentityCp =:= ?CP_ESCAPE ->
            <<"escape">>;
        _ when IdentityCp =:= ?CP_TAB ->
            <<"tab">>;
        _ when IdentityCp =:= ?CP_ENTER orelse IdentityCp =:= ?CP_KP_ENTER ->
            <<"enter">>;
        _ when IdentityCp =:= ?CP_SPACE ->
            <<"space">>;
        _ when IdentityCp =:= ?CP_BACKSPACE ->
            <<"backspace">>;
        _ when IdentityCp =:= ?CP_DELETE ->
            <<"delete">>;
        _ when IdentityCp =:= ?CP_INSERT ->
            <<"insert">>;
        _ when IdentityCp =:= ?CP_HOME ->
            <<"home">>;
        _ when IdentityCp =:= ?CP_END ->
            <<"end">>;
        _ when IdentityCp =:= ?CP_PAGE_UP ->
            <<"pageUp">>;
        _ when IdentityCp =:= ?CP_PAGE_DOWN ->
            <<"pageDown">>;
        _ when IdentityCp =< ?CP_F1 andalso IdentityCp >= ?CP_F12 ->
            <<"f", (integer_to_binary(?CP_F1 - IdentityCp + 1))/binary>>;
        _ when IdentityCp =:= ?CP_UP ->
            <<"up">>;
        _ when IdentityCp =:= ?CP_DOWN ->
            <<"down">>;
        _ when IdentityCp =:= ?CP_LEFT ->
            <<"left">>;
        _ when IdentityCp =:= ?CP_RIGHT ->
            <<"right">>;
        _ when IdentityCp >= $0 andalso IdentityCp =< $9 ->
            <<IdentityCp>>;
        _ when IdentityCp >= $a andalso IdentityCp =< $z ->
            <<IdentityCp>>;
        _ when IsKnownSymbol ->
            <<IdentityCp>>;
        _ ->
            nil
    end.

encode_utf_8(Codepoint) ->
    case
        Codepoint < 0 orelse Codepoint > 16#10FFFF orelse
            (Codepoint >= 16#D800 andalso Codepoint =< 16#DFFF)
    of
        true -> nil;
        false -> <<Codepoint/utf8>>
    end.

parse_key_fallback(Data) ->
    case pi_keys_sequences:lookup_legacy_sequence_key_id(Data) of
        KeyId when is_binary(KeyId) ->
            KeyId;
        nil ->
            fallback_cond(Data)
    end.

fallback_cond(Data) ->
    IsTwoByte = byte_size(Data) =:= 2 andalso binary:at(Data, 0) =:= 16#1B,
    case true of
        _ when Data =:= <<27>> ->
            <<"escape">>;
        _ when Data =:= <<16#1C>> ->
            <<"ctrl+\\">>;
        _ when Data =:= <<16#1D>> ->
            <<"ctrl+]">>;
        _ when Data =:= <<16#1F>> ->
            <<"ctrl+-">>;
        _ when Data =:= <<27, 27>> ->
            <<"ctrl+alt+[">>;
        _ when Data =:= <<27, 16#1C>> ->
            <<"ctrl+alt+\\">>;
        _ when Data =:= <<27, 16#1D>> ->
            <<"ctrl+alt+]">>;
        _ when Data =:= <<27, 16#1F>> ->
            <<"ctrl+alt+-">>;
        _ when Data =:= <<"\t">> ->
            <<"tab">>;
        _ when
            Data =:= <<"\r">> orelse Data =:= <<"\n">> orelse
                Data =:= <<"\eOM">>
        ->
            <<"enter">>;
        _ when Data =:= <<0>> ->
            <<"ctrl+space">>;
        _ when Data =:= <<" ">> ->
            <<"space">>;
        _ when Data =:= <<16#7F>> ->
            <<"backspace">>;
        _ when Data =:= <<16#08>> ->
            case is_windows_terminal_session() of
                true -> <<"ctrl+backspace">>;
                false -> <<"backspace">>
            end;
        _ when Data =:= <<"\e[Z">> ->
            <<"shift+tab">>;
        _ when Data =:= <<"\e\r">> ->
            <<"alt+enter">>;
        _ when Data =:= <<"\e ">> ->
            <<"alt+space">>;
        _ when Data =:= <<"\e\x7f">> orelse Data =:= <<"\e\b">> ->
            <<"alt+backspace">>;
        _ when Data =:= <<"\eB">> ->
            <<"alt+left">>;
        _ when Data =:= <<"\eF">> ->
            <<"alt+right">>;
        _ when IsTwoByte ->
            two_byte_fallback(binary:at(Data, 1));
        _ when Data =:= <<"\e[A">> ->
            <<"up">>;
        _ when Data =:= <<"\e[B">> ->
            <<"down">>;
        _ when Data =:= <<"\e[C">> ->
            <<"right">>;
        _ when Data =:= <<"\e[D">> ->
            <<"left">>;
        _ when Data =:= <<"\e[H">> orelse Data =:= <<"\eOH">> ->
            <<"home">>;
        _ when Data =:= <<"\e[F">> orelse Data =:= <<"\eOF">> ->
            <<"end">>;
        _ when Data =:= <<"\e[3~">> ->
            <<"delete">>;
        _ when Data =:= <<"\e[5~">> ->
            <<"pageUp">>;
        _ when Data =:= <<"\e[6~">> ->
            <<"pageDown">>;
        _ when byte_size(Data) =:= 1 ->
            one_byte_fallback(binary:at(Data, 0), Data);
        _ ->
            nil
    end.

two_byte_fallback(Code) ->
    IsSymbol = binary:match(?SYMBOL_KEYS, <<Code>>) =/= nomatch,
    case true of
        _ when Code >= 1 andalso Code =< 26 ->
            <<"ctrl+alt+", (Code + 96)>>;
        _ when
            (Code >= 97 andalso Code =< 122) orelse
                (Code >= 48 andalso Code =< 57) orelse
                IsSymbol
        ->
            <<"alt+", Code>>;
        _ ->
            nil
    end.

one_byte_fallback(Code, Data) ->
    case true of
        _ when Code >= 1 andalso Code =< 26 -> <<"ctrl+", (Code + 96)>>;
        _ when Code >= 32 andalso Code =< 126 -> Data;
        _ -> nil
    end.

decode_printable_key(Data) ->
    case pi_keys_csi:parse_modify_other_keys_sequence(Data) of
        nil ->
            nil;
        #{codepoint := Codepoint, modifier := Modifier0} ->
            Modifier = Modifier0 band bnot (?LOCK_MASK),
            case (Modifier band bnot (?MOD_SHIFT)) =/= 0 of
                true ->
                    nil;
                false ->
                    case Codepoint < 32 of
                        true -> nil;
                        false -> encode_utf_8(Codepoint)
                    end
            end
    end.
