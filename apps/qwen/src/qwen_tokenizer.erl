%% coding: utf-8
-module(qwen_tokenizer).

-export([
    nfc/1,
    encode/2, encode/3,
    decode/2,
    token_id/2,
    pretokenize/1,
    byte_level/1,
    byte_level_decode/1,
    make/4,
    load/1
]).

-export_type([tokenizer/0]).

-type tokenizer() :: map().

-spec nfc(binary()) -> binary().
-spec encode(tokenizer(), binary()) -> [non_neg_integer()].
-spec encode(tokenizer(), binary(), [{atom(), term()}]) -> [non_neg_integer()].
-spec decode(tokenizer(), [non_neg_integer()]) -> binary().
-spec token_id(tokenizer(), binary()) -> {ok, non_neg_integer()} | error.
-spec pretokenize(binary()) -> [binary()].
-spec byte_level(binary()) -> binary().
-spec byte_level_decode(binary()) -> binary().
-spec make(
    [{binary(), non_neg_integer()}],
    [{binary(), binary()}],
    [{binary(), non_neg_integer()}],
    non_neg_integer()
) -> tokenizer().
-spec load(binary()) -> tokenizer().

-define(BYTE_TO_UCHAR,
    {256, 257, 258, 259, 260, 261, 262, 263, 264, 265, 266, 267, 268, 269, 270,
        271, 272, 273, 274, 275, 276, 277, 278, 279, 280, 281, 282, 283, 284,
        285, 286, 287, 288, 33, 34, 35, 36, 37, 38, 39, 40, 41, 42, 43, 44, 45,
        46, 47, 48, 49, 50, 51, 52, 53, 54, 55, 56, 57, 58, 59, 60, 61, 62, 63,
        64, 65, 66, 67, 68, 69, 70, 71, 72, 73, 74, 75, 76, 77, 78, 79, 80, 81,
        82, 83, 84, 85, 86, 87, 88, 89, 90, 91, 92, 93, 94, 95, 96, 97, 98, 99,
        100, 101, 102, 103, 104, 105, 106, 107, 108, 109, 110, 111, 112, 113,
        114, 115, 116, 117, 118, 119, 120, 121, 122, 123, 124, 125, 126, 289,
        290, 291, 292, 293, 294, 295, 296, 297, 298, 299, 300, 301, 302, 303,
        304, 305, 306, 307, 308, 309, 310, 311, 312, 313, 314, 315, 316, 317,
        318, 319, 320, 321, 322, 161, 162, 163, 164, 165, 166, 167, 168, 169,
        170, 171, 172, 323, 174, 175, 176, 177, 178, 179, 180, 181, 182, 183,
        184, 185, 186, 187, 188, 189, 190, 191, 192, 193, 194, 195, 196, 197,
        198, 199, 200, 201, 202, 203, 204, 205, 206, 207, 208, 209, 210, 211,
        212, 213, 214, 215, 216, 217, 218, 219, 220, 221, 222, 223, 224, 225,
        226, 227, 228, 229, 230, 231, 232, 233, 234, 235, 236, 237, 238, 239,
        240, 241, 242, 243, 244, 245, 246, 247, 248, 249, 250, 251, 252, 253,
        254, 255}
).
-define(UCHAR_TO_BYTE, #{
    256 => 0,
    257 => 1,
    258 => 2,
    259 => 3,
    260 => 4,
    261 => 5,
    262 => 6,
    263 => 7,
    264 => 8,
    265 => 9,
    266 => 10,
    267 => 11,
    268 => 12,
    269 => 13,
    270 => 14,
    271 => 15,
    272 => 16,
    273 => 17,
    274 => 18,
    275 => 19,
    276 => 20,
    277 => 21,
    278 => 22,
    279 => 23,
    280 => 24,
    281 => 25,
    282 => 26,
    283 => 27,
    284 => 28,
    285 => 29,
    286 => 30,
    287 => 31,
    288 => 32,
    33 => 33,
    34 => 34,
    35 => 35,
    36 => 36,
    37 => 37,
    38 => 38,
    39 => 39,
    40 => 40,
    41 => 41,
    42 => 42,
    43 => 43,
    44 => 44,
    45 => 45,
    46 => 46,
    47 => 47,
    48 => 48,
    49 => 49,
    50 => 50,
    51 => 51,
    52 => 52,
    53 => 53,
    54 => 54,
    55 => 55,
    56 => 56,
    57 => 57,
    58 => 58,
    59 => 59,
    60 => 60,
    61 => 61,
    62 => 62,
    63 => 63,
    64 => 64,
    65 => 65,
    66 => 66,
    67 => 67,
    68 => 68,
    69 => 69,
    70 => 70,
    71 => 71,
    72 => 72,
    73 => 73,
    74 => 74,
    75 => 75,
    76 => 76,
    77 => 77,
    78 => 78,
    79 => 79,
    80 => 80,
    81 => 81,
    82 => 82,
    83 => 83,
    84 => 84,
    85 => 85,
    86 => 86,
    87 => 87,
    88 => 88,
    89 => 89,
    90 => 90,
    91 => 91,
    92 => 92,
    93 => 93,
    94 => 94,
    95 => 95,
    96 => 96,
    97 => 97,
    98 => 98,
    99 => 99,
    100 => 100,
    101 => 101,
    102 => 102,
    103 => 103,
    104 => 104,
    105 => 105,
    106 => 106,
    107 => 107,
    108 => 108,
    109 => 109,
    110 => 110,
    111 => 111,
    112 => 112,
    113 => 113,
    114 => 114,
    115 => 115,
    116 => 116,
    117 => 117,
    118 => 118,
    119 => 119,
    120 => 120,
    121 => 121,
    122 => 122,
    123 => 123,
    124 => 124,
    125 => 125,
    126 => 126,
    289 => 127,
    290 => 128,
    291 => 129,
    292 => 130,
    293 => 131,
    294 => 132,
    295 => 133,
    296 => 134,
    297 => 135,
    298 => 136,
    299 => 137,
    300 => 138,
    301 => 139,
    302 => 140,
    303 => 141,
    304 => 142,
    305 => 143,
    306 => 144,
    307 => 145,
    308 => 146,
    309 => 147,
    310 => 148,
    311 => 149,
    312 => 150,
    313 => 151,
    314 => 152,
    315 => 153,
    316 => 154,
    317 => 155,
    318 => 156,
    319 => 157,
    320 => 158,
    321 => 159,
    322 => 160,
    161 => 161,
    162 => 162,
    163 => 163,
    164 => 164,
    165 => 165,
    166 => 166,
    167 => 167,
    168 => 168,
    169 => 169,
    170 => 170,
    171 => 171,
    172 => 172,
    323 => 173,
    174 => 174,
    175 => 175,
    176 => 176,
    177 => 177,
    178 => 178,
    179 => 179,
    180 => 180,
    181 => 181,
    182 => 182,
    183 => 183,
    184 => 184,
    185 => 185,
    186 => 186,
    187 => 187,
    188 => 188,
    189 => 189,
    190 => 190,
    191 => 191,
    192 => 192,
    193 => 193,
    194 => 194,
    195 => 195,
    196 => 196,
    197 => 197,
    198 => 198,
    199 => 199,
    200 => 200,
    201 => 201,
    202 => 202,
    203 => 203,
    204 => 204,
    205 => 205,
    206 => 206,
    207 => 207,
    208 => 208,
    209 => 209,
    210 => 210,
    211 => 211,
    212 => 212,
    213 => 213,
    214 => 214,
    215 => 215,
    216 => 216,
    217 => 217,
    218 => 218,
    219 => 219,
    220 => 220,
    221 => 221,
    222 => 222,
    223 => 223,
    224 => 224,
    225 => 225,
    226 => 226,
    227 => 227,
    228 => 228,
    229 => 229,
    230 => 230,
    231 => 231,
    232 => 232,
    233 => 233,
    234 => 234,
    235 => 235,
    236 => 236,
    237 => 237,
    238 => 238,
    239 => 239,
    240 => 240,
    241 => 241,
    242 => 242,
    243 => 243,
    244 => 244,
    245 => 245,
    246 => 246,
    247 => 247,
    248 => 248,
    249 => 249,
    250 => 250,
    251 => 251,
    252 => 252,
    253 => 253,
    254 => 254,
    255 => 255
}).

nfc(S) ->
    case unicode:characters_to_nfc_binary(S) of
        Bin when is_binary(Bin) -> Bin;
        Error -> erlang:error({unicode_nfc_failed, Error})
    end.

token_id(T, Token) ->
    case maps:find(Token, maps:get(vocab, T)) of
        {ok, Id} -> {ok, Id};
        error -> error
    end.

encode(T, Text) ->
    encode(T, Text, []).

encode(T, Text, Opts) ->
    AddEos = opt(add_eos, Opts, true),
    MaxLength = opt(max_length, Opts, infinity),
    Ids0 = encode_chunks(split_added(Text, T), T, []),
    Ids =
        case AddEos of
            true -> Ids0 ++ [maps:get(eos_id, T)];
            false -> Ids0
        end,
    case MaxLength =/= infinity andalso length(Ids) > MaxLength of
        true -> lists:sublist(Ids, MaxLength);
        false -> Ids
    end.

encode_chunks([], _T, Acc) ->
    lists:reverse(Acc);
encode_chunks([{Chunk, true} | Rest], T, Acc) ->
    Id = maps:get(Chunk, maps:get(added, T)),
    encode_chunks(Rest, T, [Id | Acc]);
encode_chunks([{Chunk, false} | Rest], T, Acc) ->
    Ids = encode_normal(T, Chunk),
    encode_chunks(Rest, T, lists:reverse(Ids) ++ Acc).

decode(T, Ids) ->
    iolist_to_binary([decode_token(T, Id) || Id <- Ids]).

decode_token(T, Id) ->
    case maps:find(Id, maps:get(id_to_added, T)) of
        {ok, Added} ->
            Added;
        error ->
            case maps:find(Id, maps:get(id_to_token, T)) of
                {ok, Tok} -> byte_level_decode(Tok);
                error -> <<>>
            end
    end.

pretokenize(S) ->
    case unicode:characters_to_list(S) of
        Chars0 when is_list(Chars0) ->
            Chars = list_to_tuple(Chars0),
            do_pretokenize(Chars, 0, tuple_size(Chars), []);
        Error ->
            erlang:error({unicode_list_failed, Error})
    end.

do_pretokenize(_Chars, I, N, Acc) when I >= N ->
    lists:reverse(Acc);
do_pretokenize(Chars, I, N, Acc) ->
    Len = pretoken_len(Chars, I, N),
    Tok = chars_to_binary(Chars, I, Len),
    do_pretokenize(Chars, I + Len, N, [Tok | Acc]).

chars_to_binary(Chars, I, Len) ->
    unicode:characters_to_binary([
        element(K + 1, Chars)
     || K <- lists:seq(I, I + Len - 1)
    ]).

pretoken_len(Chars, I, N) ->
    X = element(I + 1, Chars),
    Candidates = [
        contraction(Chars, I, N, X),
        letters_with_optional_prefix(Chars, I, N, X),
        case number(X) of
            true -> 1;
            false -> nil
        end,
        punct_run(Chars, I, N, X),
        ws_newline_run(Chars, I, N),
        ws_not_followed_by_nonspace(Chars, I, N, X),
        case ws(X) of
            true -> ws_run_end(Chars, I, N) - I;
            false -> nil
        end
    ],
    case first_defined(Candidates) of
        nil -> 1;
        Len -> Len
    end.

first_defined([]) -> nil;
first_defined([nil | T]) -> first_defined(T);
first_defined([V | _]) -> V.

letter(Cp) when Cp >= 16#41, Cp =< 16#5A -> true;
letter(Cp) when Cp >= 16#61, Cp =< 16#7A -> true;
letter(Cp) when Cp < 16#80 -> false;
letter(Cp) -> re_match(<<Cp/utf8>>, <<"\\p{L}">>).

number(Cp) when Cp >= 16#30, Cp =< 16#39 -> true;
number(Cp) when Cp < 16#80 -> false;
number(Cp) -> re_match(<<Cp/utf8>>, <<"\\p{N}">>).

ws(Cp) when Cp >= 16#09, Cp =< 16#0D -> true;
ws(16#20) -> true;
ws(Cp) when Cp < 16#80 -> false;
ws(Cp) -> re_match(<<Cp/utf8>>, <<"\\s">>).

cr_or_lf(16#0D) -> true;
cr_or_lf(16#0A) -> true;
cr_or_lf(_) -> false.

re_match(Bin, Pattern) ->
    case re:run(Bin, Pattern, [unicode, {capture, none}]) of
        nomatch -> false;
        _ -> true
    end.

lower_ascii(C) when C >= 16#41, C =< 16#5A -> C + 32;
lower_ascii(C) when C >= 16#61, C =< 16#7A -> C;
lower_ascii(_) -> 0.

contraction(Chars, I, N, X) when X =:= 16#27, I + 1 < N ->
    C1 = lower_ascii(element(I + 2, Chars)),
    Two = lists:member(C1, [16#73, 16#74, 16#6D, 16#64]),
    C2 =
        case I + 2 < N of
            true -> lower_ascii(element(I + 3, Chars));
            false -> 0
        end,
    Three =
        I + 2 < N andalso
            lists:member({C1, C2}, [
                {16#72, 16#65}, {16#76, 16#65}, {16#6C, 16#6C}
            ]),
    case true of
        _ when Two -> 2;
        _ when Three -> 3;
        _ -> nil
    end;
contraction(_Chars, _I, _N, _X) ->
    nil.

letters_with_optional_prefix(Chars, I, N, X) ->
    HasPrefix =
        not letter(X) andalso X =/= 16#0D andalso X =/= 16#0A andalso
            not number(X),
    Start =
        case HasPrefix andalso I + 1 < N of
            true -> I + 1;
            false -> I
        end,
    IsLetterX = letter(X),
    IsLetterStart = letter(element(Start + 1, Chars)),
    case true of
        _ when not HasPrefix andalso IsLetterX ->
            letters_end(Chars, Start, N) - I;
        _ when HasPrefix andalso IsLetterStart ->
            letters_end(Chars, Start, N) - I;
        _ ->
            nil
    end.

letters_end(Chars, J, N) ->
    case J < N andalso letter(element(J + 1, Chars)) of
        true -> letters_end(Chars, J + 1, N);
        false -> J
    end.

punct_run(Chars, I, N, X) ->
    J =
        case X =:= 16#20 of
            true -> I + 1;
            false -> I
        end,
    K = non_special_end(Chars, J, N),
    case K > J of
        true -> crlf_end(Chars, K, N) - I;
        false -> nil
    end.

non_special_end(Chars, K, N) ->
    case
        K < N andalso not ws(element(K + 1, Chars)) andalso
            not letter(element(K + 1, Chars)) andalso
            not number(element(K + 1, Chars))
    of
        true -> non_special_end(Chars, K + 1, N);
        false -> K
    end.

crlf_end(Chars, E, N) ->
    case E < N andalso cr_or_lf(element(E + 1, Chars)) of
        true -> crlf_end(Chars, E + 1, N);
        false -> E
    end.

ws_newline_run(Chars, I, N) ->
    K = ws_run_end(Chars, I, N),
    Last = last_crlf(Chars, I, K, -1),
    case Last >= 0 of
        true -> Last + 1 - I;
        false -> nil
    end.

last_crlf(Chars, M, K, Last) when M < K ->
    Last1 =
        case cr_or_lf(element(M + 1, Chars)) of
            true -> M;
            false -> Last
        end,
    last_crlf(Chars, M + 1, K, Last1);
last_crlf(_Chars, _M, _K, Last) ->
    Last.

ws_run_end(Chars, K, N) ->
    case K < N andalso ws(element(K + 1, Chars)) of
        true -> ws_run_end(Chars, K + 1, N);
        false -> K
    end.

ws_not_followed_by_nonspace(Chars, I, N, X) ->
    case ws(X) of
        false ->
            nil;
        true ->
            K = ws_run_end(Chars, I, N),
            case true of
                _ when K >= N -> K - I;
                _ when K - I >= 2 -> K - 1 - I;
                _ -> nil
            end
    end.

byte_level(S) ->
    iolist_to_binary([<<(element(B + 1, ?BYTE_TO_UCHAR))/utf8>> || <<B>> <= S]).

byte_level_decode(S) ->
    iolist_to_binary([
        case maps:find(Cp, ?UCHAR_TO_BYTE) of
            {ok, B} -> <<B>>;
            error -> <<Cp/utf8>>
        end
     || <<Cp/utf8>> <= S
    ]).

make(Vocab, Merges, Added, EosId) ->
    VocabMap = maps:from_list(Vocab),
    MergeMap = maps:from_list(
        [
            {<<A/binary, 0, B/binary>>, Rank}
         || {{A, B}, Rank} <- index1(Merges)
        ]
    ),
    AddedMap = maps:from_list(Added),
    AddedSorted = lists:sort(
        fun(A, B) -> byte_size(A) >= byte_size(B) end,
        [Tok || {Tok, _Id} <- Added]
    ),
    #{
        vocab => VocabMap,
        merges => MergeMap,
        added => AddedMap,
        added_sorted => AddedSorted,
        eos_id => EosId,
        id_to_token => maps:from_list([{Id, Tok} || {Tok, Id} <- Vocab]),
        id_to_added => maps:from_list([{Id, Tok} || {Tok, Id} <- Added])
    }.

load(Path) ->
    {ok, Bin} = file:read_file(Path),
    Json = json:decode(Bin),
    Model = maps:get(<<"model">>, Json, #{}),
    VocabMap = maps:get(<<"vocab">>, Model, #{}),
    Vocab = maps:to_list(VocabMap),
    Merges0 = maps:get(<<"merges">>, Model, []),
    Merges = lists:append([parse_merge(M) || M <- Merges0]),
    Added0 = maps:get(<<"added_tokens">>, Json, []),
    Added = lists:append([parse_added(Item) || Item <- Added0]),
    make(Vocab, Merges, Added, 151643).

parse_merge([A, B]) when is_binary(A), is_binary(B) -> [{A, B}];
parse_merge(S) when is_binary(S) ->
    case binary:split(S, <<" ">>) of
        [A, B] -> [{A, B}];
        _ -> []
    end;
parse_merge(_) ->
    [].

parse_added(Item) when is_map(Item) ->
    case {maps:get(<<"content">>, Item, nil), maps:get(<<"id">>, Item, nil)} of
        {C, I} when is_binary(C), is_integer(I) -> [{C, I}];
        _ -> []
    end;
parse_added(_) ->
    [].

encode_normal(T, S) ->
    Pretokens = pretokenize(nfc(S)),
    lists:append([
        lists:append([
            case maps:find(P, maps:get(vocab, T)) of
                {ok, Id} -> [Id];
                error -> []
            end
         || P <- bpe(T, [<<Cp/utf8>> || <<Cp/utf8>> <= byte_level(Pretok)])
        ])
     || Pretok <- Pretokens
    ]).

split_added(Text, T) ->
    do_split_added(Text, T, 0, byte_size(Text), [], []).

do_split_added(_Text, _T, I, N, Buf, Acc) when I >= N ->
    lists:reverse(flush(Buf, Acc));
do_split_added(Text, T, I, N, Buf, Acc) ->
    case find_added(maps:get(added_sorted, T), Text, I) of
        nil ->
            <<C/utf8, _/binary>> = binary_part(Text, I, N - I),
            do_split_added(
                Text, T, I + byte_size(<<C/utf8>>), N, [<<C/utf8>> | Buf], Acc
            );
        Tok ->
            do_split_added(Text, T, I + byte_size(Tok), N, [], [
                {Tok, true} | flush(Buf, Acc)
            ])
    end.

find_added([], _Text, _I) ->
    nil;
find_added([Tok | Rest], Text, I) ->
    case starts_with(Text, I, Tok) of
        true -> Tok;
        false -> find_added(Rest, Text, I)
    end.

starts_with(Text, Pos, Tok) ->
    Lt = byte_size(Tok),
    Pos + Lt =< byte_size(Text) andalso binary_part(Text, Pos, Lt) =:= Tok.

flush([], Acc) -> Acc;
flush(Buf, Acc) -> [{iolist_to_binary(lists:reverse(Buf)), false} | Acc].

bpe(T, Parts) ->
    case best_merge(T, Parts) of
        nil ->
            Parts;
        {First, Second} ->
            bpe(
                T,
                merge_all(
                    Parts, First, Second, <<First/binary, Second/binary>>, []
                )
            )
    end.

best_merge(_T, []) ->
    nil;
best_merge(_T, [_]) ->
    nil;
best_merge(T, Parts) ->
    Best = lists:foldl(
        fun({A, B}, Best0) ->
            Key = <<A/binary, 0, B/binary>>,
            case maps:find(Key, maps:get(merges, T)) of
                {ok, Rank} ->
                    case Best0 of
                        {BR, _, _} when Rank < BR -> {Rank, A, B};
                        nil -> {Rank, A, B};
                        _ -> Best0
                    end;
                error ->
                    Best0
            end
        end,
        nil,
        pairs(Parts)
    ),
    case Best of
        {_Rank, A2, B2} -> {A2, B2};
        nil -> nil
    end.

pairs([A, B | Rest]) -> [{A, B} | pairs([B | Rest])];
pairs(_) -> [].

merge_all([], _First, _Second, _Merged, Acc) ->
    lists:reverse(Acc);
merge_all([X, Y | Rest], First, Second, Merged, Acc) ->
    case X =:= First andalso Y =:= Second of
        true -> merge_all(Rest, First, Second, Merged, [Merged | Acc]);
        false -> merge_all([Y | Rest], First, Second, Merged, [X | Acc])
    end;
merge_all([X | Rest], First, Second, Merged, Acc) ->
    merge_all(Rest, First, Second, Merged, [X | Acc]).

index1(List) -> index1(List, 0, []).
index1([], _I, Acc) -> lists:reverse(Acc);
index1([H | T], I, Acc) -> index1(T, I + 1, [{H, I} | Acc]).

opt(Key, Opts, Default) ->
    case lists:keyfind(Key, 1, Opts) of
        {Key, Value} -> Value;
        false -> Default
    end.
