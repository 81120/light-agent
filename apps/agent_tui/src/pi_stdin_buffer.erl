-module(pi_stdin_buffer).

-export([
    default_sequence_timeout_ms/0,
    default_escape_timeout_ms/0,
    bracketed_paste_start/0,
    bracketed_paste_end/0,
    is_control_string/1,
    is_complete_sequence/1,
    extract_complete_sequences/1,
    create/2,
    process/2,
    flush/1,
    pending/1,
    has_pending/1,
    is_pending_escape/1,
    clear/1,
    get_buffer/1
]).

-export_type([buffer/0]).

-type buffer() :: #{
    buffer := binary(),
    paste_mode := boolean(),
    paste_buffer := binary(),
    on_data := fun((binary()) -> any()),
    on_paste := fun((binary()) -> any())
}.

-spec default_sequence_timeout_ms() -> pos_integer().
-spec default_escape_timeout_ms() -> pos_integer().
-spec bracketed_paste_start() -> binary().
-spec bracketed_paste_end() -> binary().
-spec is_control_string(binary()) -> boolean().
-spec is_complete_sequence(binary()) -> complete | incomplete | not_escape.
-spec extract_complete_sequences(binary()) -> {[binary()], binary()}.
-spec create(fun((binary()) -> any()), fun((binary()) -> any())) -> buffer().
-spec process(buffer(), binary()) -> buffer().
-spec flush(buffer()) -> buffer().
-spec pending(buffer()) -> none | escape | sequence.
-spec has_pending(buffer()) -> boolean().
-spec is_pending_escape(buffer()) -> boolean().
-spec clear(buffer()) -> buffer().
-spec get_buffer(buffer()) -> binary().

-define(ESC, <<16#1B>>).

default_sequence_timeout_ms() -> 50.
default_escape_timeout_ms() -> 10.
bracketed_paste_start() -> <<"\e[200~">>.
bracketed_paste_end() -> <<"\e[201~">>.

is_control_string(Data) ->
    starts_with(Data, <<"\e]">>) orelse
        starts_with(Data, <<"\eP">>) orelse
        starts_with(Data, <<"\e_">>).

is_complete_sequence(Data) ->
    case starts_with(Data, ?ESC) of
        false ->
            not_escape;
        true ->
            case byte_size(Data) of
                1 ->
                    incomplete;
                _ ->
                    case binary:at(Data, 1) of
                        $[ ->
                            case
                                byte_size(Data) >= 3 andalso
                                    binary:at(Data, 2) =:= $M
                            of
                                true ->
                                    case byte_size(Data) >= 6 of
                                        true -> complete;
                                        false -> incomplete
                                    end;
                                false ->
                                    is_complete_csi_sequence(Data)
                            end;
                        $] ->
                            is_complete_osc_sequence(Data);
                        C when C =:= $P; C =:= $_ ->
                            case ends_with(Data, <<"\e\\">>) of
                                true -> complete;
                                false -> incomplete
                            end;
                        $O ->
                            case byte_size(Data) >= 3 of
                                true -> complete;
                                false -> incomplete
                            end;
                        _ ->
                            complete
                    end
            end
    end.

is_complete_csi_sequence(Data) ->
    N = byte_size(Data),
    case N < 3 of
        true ->
            incomplete;
        false ->
            LastCode = binary:at(Data, N - 1),
            case LastCode >= 16#40 andalso LastCode =< 16#7E of
                false ->
                    incomplete;
                true ->
                    case binary:at(Data, 2) of
                        $< ->
                            Payload = binary_part(Data, 2, N - 2),
                            case is_sgr_mouse_payload(Payload) of
                                true -> complete;
                                false -> incomplete
                            end;
                        _ ->
                            complete
                    end
            end
    end.

is_complete_osc_sequence(Data) ->
    case ends_with(Data, <<"\e\\">>) orelse ends_with(Data, <<7>>) of
        true -> complete;
        false -> incomplete
    end.

extract_complete_sequences(Buffer) ->
    {Sequences, _Pos, Remainder} = extract_loop(Buffer, 0, []),
    {lists:reverse(Sequences), Remainder}.

extract_loop(Buffer, Pos, Acc) ->
    N = byte_size(Buffer),
    case true of
        _ when Pos >= N ->
            {Acc, Pos, <<>>};
        _ ->
            case binary:at(Buffer, Pos) =/= 16#1B of
                true ->
                    CharLen = utf8_decode_length(Buffer, Pos),
                    extract_loop(
                        Buffer,
                        Pos + CharLen,
                        [binary_part(Buffer, Pos, CharLen) | Acc]
                    );
                false ->
                    scan(Buffer, Pos, N - Pos, 1, Acc)
            end
    end.

scan(Buffer, Pos, RemLen, SeqEnd, Acc) ->
    case SeqEnd > RemLen of
        true ->
            {Acc, Pos, binary_part(Buffer, Pos, RemLen)};
        false ->
            Candidate = binary_part(Buffer, Pos, SeqEnd),
            case is_complete_sequence(Candidate) of
                complete ->
                    case
                        SeqEnd =:= 2 andalso
                            binary:at(Buffer, Pos + 1) =:= 16#1B andalso
                            SeqEnd < RemLen andalso
                            lists:member(binary:at(Buffer, Pos + 2), [
                                $[, $], $O, $P, $_
                            ])
                    of
                        true ->
                            extract_loop(Buffer, Pos + 1, [<<16#1B>> | Acc]);
                        false ->
                            extract_loop(Buffer, Pos + SeqEnd, [Candidate | Acc])
                    end;
                incomplete ->
                    scan(Buffer, Pos, RemLen, SeqEnd + 1, Acc);
                not_escape ->
                    extract_loop(Buffer, Pos + SeqEnd, [Candidate | Acc])
            end
    end.

utf8_decode_length(Bin, Pos) ->
    case Pos < byte_size(Bin) of
        false ->
            1;
        true ->
            B = binary:at(Bin, Pos),
            case true of
                _ when B >= 16#C0 andalso B =< 16#DF -> 2;
                _ when B >= 16#E0 andalso B =< 16#EF -> 3;
                _ when B >= 16#F0 andalso B =< 16#F7 -> 4;
                _ -> 1
            end
    end.

create(OnData, OnPaste) ->
    #{
        buffer => <<>>,
        paste_mode => false,
        paste_buffer => <<>>,
        on_data => OnData,
        on_paste => OnPaste
    }.

process(T, Data) ->
    Str =
        case byte_size(Data) =:= 1 andalso binary:at(Data, 0) > 127 of
            true -> <<16#1B, (binary:at(Data, 0) - 128)>>;
            false -> Data
        end,
    Buffer = maps:get(buffer, T),
    case Str =:= <<>> andalso Buffer =:= <<>> of
        true ->
            (maps:get(on_data, T))(<<>>),
            T;
        false ->
            T1 = T#{buffer := <<Buffer/binary, Str/binary>>},
            case maps:get(paste_mode, T1) of
                true ->
                    T2 = T1#{
                        paste_buffer :=
                            <<
                                (maps:get(paste_buffer, T1))/binary,
                                Buffer/binary,
                                Str/binary
                            >>,
                        buffer := <<>>
                    },
                    finish_paste(T2);
                false ->
                    process_buffer(T1)
            end
    end.

process_buffer(T) ->
    Buffer = maps:get(buffer, T),
    case find_substring(Buffer, bracketed_paste_start(), 0) of
        {ok, StartIndex} ->
            case StartIndex > 0 of
                true ->
                    BeforePaste = binary_part(Buffer, 0, StartIndex),
                    {Sequences, _} = extract_complete_sequences(BeforePaste),
                    OnData = maps:get(on_data, T),
                    lists:foreach(OnData, Sequences);
                false ->
                    ok
            end,
            After = StartIndex + byte_size(bracketed_paste_start()),
            Rest = binary_part(Buffer, After, byte_size(Buffer) - After),
            finish_paste(T#{
                buffer := <<>>, paste_mode := true, paste_buffer := Rest
            });
        error ->
            {Sequences, Remainder} = extract_complete_sequences(Buffer),
            T1 = T#{buffer := Remainder},
            OnData = maps:get(on_data, T1),
            lists:foreach(OnData, Sequences),
            T1
    end.

finish_paste(T) ->
    PasteBuffer = maps:get(paste_buffer, T),
    case find_substring(PasteBuffer, bracketed_paste_end(), 0) of
        {ok, EndIndex} ->
            EndLen = byte_size(bracketed_paste_end()),
            Pasted = binary_part(PasteBuffer, 0, EndIndex),
            Remaining =
                binary_part(
                    PasteBuffer,
                    EndIndex + EndLen,
                    byte_size(PasteBuffer) - EndIndex - EndLen
                ),
            T1 = T#{paste_mode := false, paste_buffer := <<>>},
            (maps:get(on_paste, T1))(Pasted),
            case Remaining =/= <<>> of
                true -> process(T1, Remaining);
                false -> T1
            end;
        error ->
            T
    end.

flush(T) ->
    Buffer = maps:get(buffer, T),
    case Buffer of
        <<>> ->
            T;
        _ ->
            T1 = T#{buffer := <<>>},
            case byte_size(Buffer) > 2 andalso is_control_string(Buffer) of
                true ->
                    (maps:get(on_data, T1))(binary_part(Buffer, 0, 2)),
                    process(T1, binary_part(Buffer, 2, byte_size(Buffer) - 2));
                false ->
                    (maps:get(on_data, T1))(Buffer),
                    T1
            end
    end.

pending(T) ->
    case maps:get(buffer, T) of
        <<>> -> none;
        ?ESC -> escape;
        _ -> sequence
    end.

has_pending(T) ->
    maps:get(buffer, T) =/= <<>>.

is_pending_escape(T) ->
    maps:get(buffer, T) =:= ?ESC.

clear(T) ->
    T#{buffer := <<>>, paste_mode := false, paste_buffer := <<>>}.

get_buffer(T) ->
    maps:get(buffer, T).

is_all_digits(S) ->
    S =/= <<>> andalso
        lists:all(fun(C) -> C >= $0 andalso C =< $9 end, binary_to_list(S)).

is_sgr_mouse_payload(Payload) ->
    N = byte_size(Payload),
    N >= 2 andalso lists:member(binary:at(Payload, N - 1), [$M, $m]) andalso
        is_sgr_payload(Payload, N).

is_sgr_payload(Payload, N) ->
    Inner = binary_part(Payload, 1, N - 2),
    Parts = binary:split(Inner, <<";">>, [global]),
    length(Parts) =:= 3 andalso lists:all(fun is_all_digits/1, Parts).

find_substring(S, Needle, From) ->
    case binary:match(S, Needle, [{scope, {From, byte_size(S) - From}}]) of
        {Pos, _Len} -> {ok, Pos};
        nomatch -> error
    end.

starts_with(Bin, Prefix) ->
    byte_size(Bin) >= byte_size(Prefix) andalso
        binary_part(Bin, 0, byte_size(Prefix)) =:= Prefix.

ends_with(Bin, Suffix) ->
    BinSize = byte_size(Bin),
    SuffixSize = byte_size(Suffix),
    BinSize >= SuffixSize andalso
        binary_part(Bin, BinSize - SuffixSize, SuffixSize) =:= Suffix.
