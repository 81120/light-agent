-module(pi_keys_sequences).

-export([
    legacy_key_sequences/1,
    matches_legacy_sequence/2,
    matches_legacy_modifier_sequence/3,
    lookup_legacy_sequence_key_id/1
]).

-define(MOD_SHIFT, 1).
-define(MOD_ALT, 2).
-define(MOD_CTRL, 4).

-spec legacy_key_sequences(binary()) -> [binary()].
-spec matches_legacy_sequence(binary(), [binary()]) -> boolean().
-spec matches_legacy_modifier_sequence(binary(), binary(), non_neg_integer()) ->
    boolean().
-spec lookup_legacy_sequence_key_id(binary()) -> binary() | nil.

legacy_key_sequences(<<"up">>) ->
    [<<"\e[A">>, <<"\eOA">>];
legacy_key_sequences(<<"down">>) ->
    [<<"\e[B">>, <<"\eOB">>];
legacy_key_sequences(<<"right">>) ->
    [<<"\e[C">>, <<"\eOC">>];
legacy_key_sequences(<<"left">>) ->
    [<<"\e[D">>, <<"\eOD">>];
legacy_key_sequences(<<"home">>) ->
    [<<"\e[H">>, <<"\eOH">>, <<"\e[1~">>, <<"\e[7~">>];
legacy_key_sequences(<<"end">>) ->
    [<<"\e[F">>, <<"\eOF">>, <<"\e[4~">>, <<"\e[8~">>];
legacy_key_sequences(<<"insert">>) ->
    [<<"\e[2~">>];
legacy_key_sequences(<<"delete">>) ->
    [<<"\e[3~">>];
legacy_key_sequences(<<"pageUp">>) ->
    [<<"\e[5~">>, <<"\e[[5~">>];
legacy_key_sequences(<<"pageDown">>) ->
    [<<"\e[6~">>, <<"\e[[6~">>];
legacy_key_sequences(<<"clear">>) ->
    [<<"\e[E">>, <<"\eOE">>];
legacy_key_sequences(<<"f1">>) ->
    [<<"\eOP">>, <<"\e[11~">>, <<"\e[[A">>];
legacy_key_sequences(<<"f2">>) ->
    [<<"\eOQ">>, <<"\e[12~">>, <<"\e[[B">>];
legacy_key_sequences(<<"f3">>) ->
    [<<"\eOR">>, <<"\e[13~">>, <<"\e[[C">>];
legacy_key_sequences(<<"f4">>) ->
    [<<"\eOS">>, <<"\e[14~">>, <<"\e[[D">>];
legacy_key_sequences(<<"f5">>) ->
    [<<"\e[15~">>, <<"\e[[E">>];
legacy_key_sequences(<<"f6">>) ->
    [<<"\e[17~">>];
legacy_key_sequences(<<"f7">>) ->
    [<<"\e[18~">>];
legacy_key_sequences(<<"f8">>) ->
    [<<"\e[19~">>];
legacy_key_sequences(<<"f9">>) ->
    [<<"\e[20~">>];
legacy_key_sequences(<<"f10">>) ->
    [<<"\e[21~">>];
legacy_key_sequences(<<"f11">>) ->
    [<<"\e[23~">>];
legacy_key_sequences(<<"f12">>) ->
    [<<"\e[24~">>];
legacy_key_sequences(_) ->
    [].

legacy_shift_sequences(<<"up">>) -> [<<"\e[a">>];
legacy_shift_sequences(<<"down">>) -> [<<"\e[b">>];
legacy_shift_sequences(<<"right">>) -> [<<"\e[c">>];
legacy_shift_sequences(<<"left">>) -> [<<"\e[d">>];
legacy_shift_sequences(<<"clear">>) -> [<<"\e[e">>];
legacy_shift_sequences(<<"insert">>) -> [<<"\e[2$">>];
legacy_shift_sequences(<<"delete">>) -> [<<"\e[3$">>];
legacy_shift_sequences(<<"pageUp">>) -> [<<"\e[5$">>];
legacy_shift_sequences(<<"pageDown">>) -> [<<"\e[6$">>];
legacy_shift_sequences(<<"home">>) -> [<<"\e[7$">>];
legacy_shift_sequences(<<"end">>) -> [<<"\e[8$">>];
legacy_shift_sequences(_) -> [].

legacy_ctrl_sequences(<<"up">>) -> [<<"\eOa">>];
legacy_ctrl_sequences(<<"down">>) -> [<<"\eOb">>];
legacy_ctrl_sequences(<<"right">>) -> [<<"\eOc">>];
legacy_ctrl_sequences(<<"left">>) -> [<<"\eOd">>];
legacy_ctrl_sequences(<<"clear">>) -> [<<"\eOe">>];
legacy_ctrl_sequences(<<"insert">>) -> [<<"\e[2^">>];
legacy_ctrl_sequences(<<"delete">>) -> [<<"\e[3^">>];
legacy_ctrl_sequences(<<"pageUp">>) -> [<<"\e[5^">>];
legacy_ctrl_sequences(<<"pageDown">>) -> [<<"\e[6^">>];
legacy_ctrl_sequences(<<"home">>) -> [<<"\e[7^">>];
legacy_ctrl_sequences(<<"end">>) -> [<<"\e[8^">>];
legacy_ctrl_sequences(_) -> [].

matches_legacy_sequence(Data, Sequences) ->
    lists:member(Data, Sequences).

matches_legacy_modifier_sequence(Data, Key, Modifier) ->
    case true of
        _ when Modifier =:= ?MOD_SHIFT ->
            matches_legacy_sequence(Data, legacy_shift_sequences(Key));
        _ when Modifier =:= ?MOD_CTRL ->
            matches_legacy_sequence(Data, legacy_ctrl_sequences(Key));
        _ ->
            false
    end.

legacy_sequence_key_ids() ->
    [
        {<<"\eOA">>, <<"up">>},
        {<<"\eOB">>, <<"down">>},
        {<<"\eOC">>, <<"right">>},
        {<<"\eOD">>, <<"left">>},
        {<<"\eOH">>, <<"home">>},
        {<<"\eOF">>, <<"end">>},
        {<<"\e[E">>, <<"clear">>},
        {<<"\eOE">>, <<"clear">>},
        {<<"\eOe">>, <<"ctrl+clear">>},
        {<<"\e[e">>, <<"shift+clear">>},
        {<<"\e[2~">>, <<"insert">>},
        {<<"\e[2$">>, <<"shift+insert">>},
        {<<"\e[2^">>, <<"ctrl+insert">>},
        {<<"\e[3$">>, <<"shift+delete">>},
        {<<"\e[3^">>, <<"ctrl+delete">>},
        {<<"\e[[5~">>, <<"pageUp">>},
        {<<"\e[[6~">>, <<"pageDown">>},
        {<<"\e[a">>, <<"shift+up">>},
        {<<"\e[b">>, <<"shift+down">>},
        {<<"\e[c">>, <<"shift+right">>},
        {<<"\e[d">>, <<"shift+left">>},
        {<<"\eOa">>, <<"ctrl+up">>},
        {<<"\eOb">>, <<"ctrl+down">>},
        {<<"\eOc">>, <<"ctrl+right">>},
        {<<"\eOd">>, <<"ctrl+left">>},
        {<<"\e[5$">>, <<"shift+pageUp">>},
        {<<"\e[6$">>, <<"shift+pageDown">>},
        {<<"\e[7$">>, <<"shift+home">>},
        {<<"\e[8$">>, <<"shift+end">>},
        {<<"\e[5^">>, <<"ctrl+pageUp">>},
        {<<"\e[6^">>, <<"ctrl+pageDown">>},
        {<<"\e[7^">>, <<"ctrl+home">>},
        {<<"\e[8^">>, <<"ctrl+end">>},
        {<<"\eOP">>, <<"f1">>},
        {<<"\eOQ">>, <<"f2">>},
        {<<"\eOR">>, <<"f3">>},
        {<<"\eOS">>, <<"f4">>},
        {<<"\e[11~">>, <<"f1">>},
        {<<"\e[12~">>, <<"f2">>},
        {<<"\e[13~">>, <<"f3">>},
        {<<"\e[14~">>, <<"f4">>},
        {<<"\e[[A">>, <<"f1">>},
        {<<"\e[[B">>, <<"f2">>},
        {<<"\e[[C">>, <<"f3">>},
        {<<"\e[[D">>, <<"f4">>},
        {<<"\e[[E">>, <<"f5">>},
        {<<"\e[15~">>, <<"f5">>},
        {<<"\e[17~">>, <<"f6">>},
        {<<"\e[18~">>, <<"f7">>},
        {<<"\e[19~">>, <<"f8">>},
        {<<"\e[20~">>, <<"f9">>},
        {<<"\e[21~">>, <<"f10">>},
        {<<"\e[23~">>, <<"f11">>},
        {<<"\e[24~">>, <<"f12">>},
        {<<"\eb">>, <<"alt+left">>},
        {<<"\ef">>, <<"alt+right">>},
        {<<"\ep">>, <<"alt+up">>},
        {<<"\en">>, <<"alt+down">>}
    ].

lookup_legacy_sequence_key_id(Data) ->
    case lists:keyfind(Data, 1, legacy_sequence_key_ids()) of
        {Data, KeyId} -> KeyId;
        false -> nil
    end.
