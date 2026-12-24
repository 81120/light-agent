-module(pi_terminal).

-behaviour(gen_server).

-export([
    start_link/0, start_link/1,
    start/3,
    stop/1,
    write/2,
    columns/1,
    rows/1,
    kitty_protocol_active/1,
    move_by/2,
    hide_cursor/1,
    show_cursor/1,
    clear_line/1,
    clear_from_cursor/1,
    clear_screen/1,
    set_title/2,
    set_progress/2,
    resolve_escape_timeout_ms/0
]).

-export([init/1, handle_call/3, handle_cast/2, handle_info/2]).

-export_type([terminal/0, state/0]).

-type terminal() :: pid().
-type input_callback() :: fun((binary()) -> any()).
-type resize_callback() :: fun(() -> any()).
-type call_request() ::
    {terminal_start, input_callback(), resize_callback()}
    | terminal_stop
    | {terminal_write, iodata()}
    | terminal_columns
    | terminal_rows
    | terminal_kitty_protocol_active
    | {terminal_set_progress, boolean()}.
-type info_message() ::
    {port(), {data, binary()}}
    | flush_check
    | keepalive
    | sigwinch
    | {'EXIT', term(), term()}.
-record #state{
    running = false :: boolean(),
    on_input = nil :: input_callback() | nil,
    on_resize = nil :: resize_callback() | nil,
    saved_stty = nil :: binary() | nil,
    saved_encoding = nil :: atom() | nil,
    size_cache = nil :: {pos_integer(), pos_integer()} | nil,
    progress_active = false :: boolean(),
    escape_timeout_ms = 1 :: pos_integer(),
    port = nil :: port() | nil,
    buffer = nil :: pi_stdin_buffer:buffer() | nil,
    flush_timer = nil :: reference() | nil,
    keepalive_timer = nil :: reference() | nil,
    tty_path = unresolved :: unresolved | binary() | nil
}.

-type state() :: #state{}.

-spec start_link() -> {ok, pid()} | {error, term()} | ignore.
-spec start_link([{atom(), term()}]) -> {ok, pid()} | {error, term()} | ignore.
-spec start(terminal(), input_callback(), resize_callback()) -> ok.
-spec stop(terminal()) -> ok.
-spec write(terminal(), iodata()) -> ok.
-spec columns(terminal()) -> pos_integer().
-spec rows(terminal()) -> pos_integer().
-spec kitty_protocol_active(terminal()) -> boolean().
-spec move_by(terminal(), integer()) -> ok.
-spec hide_cursor(terminal()) -> ok.
-spec show_cursor(terminal()) -> ok.
-spec clear_line(terminal()) -> ok.
-spec clear_from_cursor(terminal()) -> ok.
-spec clear_screen(terminal()) -> ok.
-spec set_title(terminal(), binary()) -> ok.
-spec set_progress(terminal(), boolean()) -> ok.
-spec resolve_escape_timeout_ms() -> pos_integer().
-spec init([]) -> {ok, state()}.
-spec handle_call(call_request(), {pid(), term()}, state()) ->
    {reply, term(), state()}.
-spec handle_cast(term(), state()) -> {noreply, state()}.
-spec handle_info(info_message(), state()) -> {noreply, state()}.

-define(SSH_ESCAPE_TIMEOUT_MS, 100).
-define(PROGRESS_ACTIVE, <<"\e]9;4;3", 7>>).
-define(PROGRESS_CLEAR, <<"\e]9;4;0", 7>>).

start_link() ->
    start_link([]).

start_link(_Opts) ->
    gen_server:start_link(?MODULE, [], []).

start(Terminal, OnInput, OnResize) ->
    gen_server:call(Terminal, {terminal_start, OnInput, OnResize}).

stop(Terminal) ->
    gen_server:call(Terminal, terminal_stop).

write(Terminal, Data) ->
    gen_server:call(Terminal, {terminal_write, Data}).

columns(Terminal) ->
    gen_server:call(Terminal, terminal_columns).

rows(Terminal) ->
    gen_server:call(Terminal, terminal_rows).

kitty_protocol_active(Terminal) ->
    gen_server:call(Terminal, terminal_kitty_protocol_active).

move_by(Terminal, Lines) when Lines > 0 ->
    write(Terminal, <<"\e[", (integer_to_binary(Lines))/binary, "B">>);
move_by(Terminal, Lines) when Lines < 0 ->
    write(Terminal, <<"\e[", (integer_to_binary(-Lines))/binary, "A">>);
move_by(_Terminal, 0) ->
    ok.

hide_cursor(Terminal) -> write(Terminal, <<"\e[?25l">>).
show_cursor(Terminal) -> write(Terminal, <<"\e[?25h">>).
clear_line(Terminal) -> write(Terminal, <<"\e[K">>).
clear_from_cursor(Terminal) -> write(Terminal, <<"\e[J">>).
clear_screen(Terminal) -> write(Terminal, <<"\e[2J\e[H">>).

set_title(Terminal, Title) ->
    Clean = pi_ansi:replace_control_characters(Title),
    write(Terminal, <<"\e]0;", Clean/binary, 7>>).

set_progress(Terminal, Active) ->
    gen_server:call(Terminal, {terminal_set_progress, Active}).

init(_Opts) ->
    process_flag(trap_exit, true),
    {ok, #state{
        running = false,
        on_input = nil,
        on_resize = nil,
        saved_stty = nil,
        saved_encoding = nil,
        size_cache = nil,
        progress_active = false,
        escape_timeout_ms = resolve_escape_timeout_ms(),
        port = nil,
        buffer = nil,
        flush_timer = nil,
        keepalive_timer = nil,
        tty_path = unresolved
    }}.

handle_call({terminal_start, OnInput, OnResize}, _From, State) ->
    Saved = stty_save(State),
    stty_raw(State),
    SavedEncoding = set_raw_stdio_encoding(),
    Port = open_port({fd, 0, 1}, [binary, in]),
    install_winch_handler(self()),
    SizeCache = refresh_size(State),
    State1 = State#state{
        running = true,
        on_input = OnInput,
        on_resize = OnResize,
        saved_stty = Saved,
        saved_encoding = SavedEncoding,
        port = Port,
        size_cache = SizeCache
    },
    Buffer =
        pi_stdin_buffer:create(
            fun(Data) -> terminal_input(State1, Data) end,
            fun(Content) ->
                terminal_input(State1, <<"\e[200~", Content/binary, "\e[201~">>)
            end
        ),
    State2 = State1#state{buffer = Buffer},
    do_write(<<"\e[?2004h">>),
    Keepalive = erlang:send_after(1000, self(), keepalive),
    {reply, ok, State2#state{keepalive_timer = Keepalive}};
handle_call(terminal_stop, _From, State) ->
    State1 = cleanup(State),
    do_write(<<"\e[?2004l">>),
    {reply, ok, State1#state{on_input = nil, on_resize = nil, running = false}};
handle_call({terminal_write, Data}, _From, State) ->
    do_write(Data),
    {reply, ok, State};
handle_call(terminal_columns, _From, State) ->
    Reply =
        case State#state.size_cache of
            {Columns, _Rows} ->
                Columns;
            nil ->
                case env_positive_int(<<"COLUMNS">>) of
                    nil -> 80;
                    V -> V
                end
        end,
    {reply, Reply, State};
handle_call(terminal_rows, _From, State) ->
    Reply =
        case State#state.size_cache of
            {_Columns, Rows} ->
                Rows;
            nil ->
                case env_positive_int(<<"LINES">>) of
                    nil -> 24;
                    V -> V
                end
        end,
    {reply, Reply, State};
handle_call(terminal_kitty_protocol_active, _From, State) ->
    {reply, false, State};
handle_call({terminal_set_progress, true}, _From, State) ->
    do_write(?PROGRESS_ACTIVE),
    {reply, ok, State#state{progress_active = true}};
handle_call({terminal_set_progress, false}, _From, State) ->
    do_write(?PROGRESS_CLEAR),
    {reply, ok, State#state{progress_active = false}}.

handle_cast(_Msg, State) ->
    {noreply, State}.

handle_info(
    {Port, {data, Data}},
    #state{port = Port, buffer = Buffer} = State
) when is_map(Buffer) ->
    Buffer1 = pi_stdin_buffer:process(Buffer, Data),
    FlushTimer = reschedule_flush(State, Buffer1),
    {noreply, State#state{buffer = Buffer1, flush_timer = FlushTimer}};
handle_info(flush_check, #state{buffer = Buffer} = State) when
    is_map(Buffer)
->
    Buffer1 = pi_stdin_buffer:flush(Buffer),
    {noreply, State#state{buffer = Buffer1, flush_timer = nil}};
handle_info(keepalive, State) ->
    case State#state.progress_active of
        true -> do_write(?PROGRESS_ACTIVE);
        false -> ok
    end,
    Keepalive = erlang:send_after(1000, self(), keepalive),
    {noreply, State#state{keepalive_timer = Keepalive}};
handle_info(sigwinch, State) ->
    SizeCache = refresh_size(State),
    State1 = State#state{size_cache = SizeCache},
    case State1#state.on_resize of
        OnResize when is_function(OnResize) -> OnResize();
        nil -> ok
    end,
    {noreply, State1};
handle_info({'EXIT', _Pid, _Reason}, State) ->
    case State#state.running of
        true -> {noreply, cleanup(State)};
        false -> {noreply, State}
    end;
handle_info(_Info, State) ->
    {noreply, State}.

terminal_input(State, Data) ->
    case State#state.on_input of
        OnInput when is_function(OnInput) -> OnInput(Data);
        nil -> ok
    end.

do_write(Data) ->
    io:put_chars(standard_io, Data).

cleanup(State) ->
    case State#state.progress_active of
        true -> do_write(?PROGRESS_CLEAR);
        false -> ok
    end,
    cancel_timer(State#state.flush_timer),
    cancel_timer(State#state.keepalive_timer),
    Port = State#state.port,
    case Port of
        nil ->
            ok;
        _ ->
            case erlang:port_info(Port) of
                undefined ->
                    ok;
                _ ->
                    try
                        port_close(Port)
                    catch
                        _:_ -> ok
                    end
            end
    end,
    remove_winch_handler(),
    restore_mode(State),
    restore_stdio_encoding(State),
    State#state{
        running = false,
        progress_active = false,
        port = nil,
        buffer = nil,
        flush_timer = nil,
        keepalive_timer = nil
    }.

set_raw_stdio_encoding() ->
    try io:getopts(standard_io) of
        Opts when is_list(Opts) ->
            Saved = proplists:get_value(encoding, Opts, unicode),
            _ = io:setopts(standard_io, [{encoding, unicode}]),
            Saved;
        _ ->
            nil
    catch
        _:_ -> nil
    end.

restore_stdio_encoding(State) ->
    case State#state.saved_encoding of
        nil ->
            ok;
        Encoding ->
            _ = io:setopts(standard_io, [{encoding, Encoding}]),
            ok
    end.

cancel_timer(nil) ->
    ok;
cancel_timer(Timer) ->
    _ = erlang:cancel_timer(Timer),
    ok.

reschedule_flush(State, Buffer) ->
    cancel_timer(State#state.flush_timer),
    case pi_stdin_buffer:has_pending(Buffer) of
        true ->
            Timeout =
                case pi_stdin_buffer:pending(Buffer) of
                    escape -> State#state.escape_timeout_ms;
                    _ -> pi_stdin_buffer:default_sequence_timeout_ms()
                end,
            erlang:send_after(Timeout, self(), flush_check);
        false ->
            nil
    end.

refresh_size(State) ->
    case query_terminal_size(State) of
        {Columns, Rows} -> {Columns, Rows};
        nil -> State#state.size_cache
    end.

query_terminal_size(State) ->
    _ = file:write_file(
        "/tmp/pi_terminal.log",
        io_lib:format("tty=~p raw=~p~n", [
            tty_device_path(State), run_stty(State, "size")
        ]),
        [append]
    ),
    Trimmed = string:trim(run_stty(State, "size")),
    case binary:split(Trimmed, <<" ">>, [global]) of
        [RowsStr, ColumnsStr] ->
            case {parse_int(RowsStr), parse_int(ColumnsStr)} of
                {{ok, R}, {ok, C}} when R > 0, C > 0 -> {C, R};
                _ -> nil
            end;
        _ ->
            nil
    end.

stty_save(State) -> string:trim(run_stty(State, "-g")).

stty_raw(State) ->
    _ = run_stty(State, "raw -echo opost -ixoff"),
    ok.

restore_mode(State) ->
    _ =
        case State#state.saved_stty of
            nil -> run_stty(State, "sane");
            Saved -> run_stty(State, Saved)
        end,
    ok.

run_stty(State, Args) ->
    ArgsBin = iolist_to_binary([Args]),
    case tty_device_path(State) of
        nil ->
            list_to_binary(
                os:cmd("stty " ++ binary_to_list(ArgsBin) ++ " < /dev/tty")
            );
        Path ->
            Dev = [stty_file_flag(), " ", Path, " "],
            list_to_binary(
                os:cmd(
                    "stty " ++ binary_to_list(iolist_to_binary(Dev)) ++
                        binary_to_list(ArgsBin)
                )
            )
    end.

tty_device_path(State) ->
    case State#state.tty_path of
        unresolved ->
            Name = string:trim(
                list_to_binary(os:cmd("ps -o tty= -p " ++ os:getpid()))
            ),
            case Name of
                <<>> -> nil;
                <<"?">> -> nil;
                _ -> <<"/dev/", Name/binary>>
            end;
        Path ->
            Path
    end.

stty_file_flag() ->
    case os:type() of
        {unix, darwin} -> "-f";
        {unix, _} -> "-F"
    end.

install_winch_handler(Pid) ->
    try
        os:set_signal(sigwinch, handle)
    catch
        _:_ -> ok
    end,
    try
        gen_event:add_handler(erl_signal_server, pi_winch_handler, Pid)
    catch
        _:_ -> ok
    end,
    ok.

remove_winch_handler() ->
    _ =
        try
            gen_event:swap_handler(
                erl_signal_server,
                {pi_winch_handler, swap},
                {pi_default_winch_handler, []}
            )
        catch
            _:_ -> ok
        end,
    try
        os:set_signal(sigwinch, default)
    catch
        _:_ -> ok
    end,
    ok.

env_positive_int(Name) ->
    case os:getenv(binary_to_list(Name)) of
        false ->
            nil;
        Value ->
            case parse_int(list_to_binary(Value)) of
                {ok, N} when N > 0 -> N;
                _ -> nil
            end
    end.

parse_int(Bin) ->
    try
        {ok, binary_to_integer(Bin)}
    catch
        _:_ -> error
    end.

resolve_escape_timeout_ms() ->
    Configured =
        case os:getenv("PI_TUI_ESC_TIMEOUT") of
            false ->
                nil;
            Value ->
                case parse_int(list_to_binary(Value)) of
                    {ok, N} -> N;
                    error -> nil
                end
        end,
    case is_integer(Configured) andalso Configured > 0 of
        true ->
            Configured;
        false ->
            case
                is_list(os:getenv("SSH_CONNECTION")) orelse
                    is_list(os:getenv("SSH_TTY"))
            of
                true -> ?SSH_ESCAPE_TIMEOUT_MS;
                false -> pi_stdin_buffer:default_escape_timeout_ms()
            end
    end.
