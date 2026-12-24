-module(pi_virtual_terminal).

-behaviour(gen_server).

-record #state{
    columns = 80 :: pos_integer(),
    rows = 24 :: pos_integer(),
    on_input = nil :: fun((binary()) -> any()) | nil,
    on_resize = nil :: fun(() -> any()) | nil,
    output = [] :: [iodata()]
}.

-type state() :: #state{}.
-type call_request() ::
    {terminal_start, fun((binary()) -> any()), fun(() -> any())}
    | terminal_stop
    | {terminal_write, iodata()}
    | terminal_columns
    | terminal_rows
    | terminal_kitty_protocol_active
    | {terminal_set_progress, boolean()}
    | {inject_input, binary()}
    | {resize, pos_integer(), pos_integer()}
    | get_output
    | clear_output.

-export([
    start_link/0, start_link/1, start_link/2,
    start/3,
    stop/1,
    write/2,
    columns/1,
    rows/1,
    kitty_protocol_active/1,
    set_progress/2,
    inject_input/2,
    resize/3,
    get_output/1,
    clear_output/1
]).

-spec start_link() -> gen_server:start_ret().
-spec start_link(pos_integer()) -> gen_server:start_ret().
-spec start_link(pos_integer(), pos_integer()) -> gen_server:start_ret().
-spec start(pid(), fun((binary()) -> any()), fun(() -> any())) -> ok.
-spec stop(pid()) -> ok.
-spec write(pid(), iodata()) -> ok.
-spec columns(pid()) -> pos_integer().
-spec rows(pid()) -> pos_integer().
-spec kitty_protocol_active(pid()) -> boolean().
-spec set_progress(pid(), boolean()) -> ok.
-spec inject_input(pid(), binary()) -> ok.
-spec resize(pid(), pos_integer(), pos_integer()) -> ok.
-spec get_output(pid()) -> binary().
-spec clear_output(pid()) -> ok.
-spec init({pos_integer(), pos_integer()}) -> {ok, state()}.
-spec handle_call(call_request(), {pid(), term()}, state()) ->
    {reply, term(), state()}.
-spec handle_cast(term(), state()) -> {noreply, state()}.

-export([init/1, handle_call/3, handle_cast/2]).

start_link() ->
    start_link(80, 24).

start_link(Width) ->
    start_link(Width, 24).

start_link(Width, Height) ->
    gen_server:start_link(?MODULE, {Width, Height}, []).

start(Vt, OnInput, OnResize) ->
    gen_server:call(Vt, {terminal_start, OnInput, OnResize}).

stop(Vt) ->
    gen_server:call(Vt, terminal_stop).

write(Vt, Data) ->
    gen_server:call(Vt, {terminal_write, Data}).

columns(Vt) ->
    gen_server:call(Vt, terminal_columns).

rows(Vt) ->
    gen_server:call(Vt, terminal_rows).

kitty_protocol_active(Vt) ->
    gen_server:call(Vt, terminal_kitty_protocol_active).

set_progress(Vt, Active) ->
    gen_server:call(Vt, {terminal_set_progress, Active}).

inject_input(Vt, Data) ->
    gen_server:call(Vt, {inject_input, Data}).

resize(Vt, Width, Height) ->
    gen_server:call(Vt, {resize, Width, Height}).

get_output(Vt) ->
    gen_server:call(Vt, get_output).

clear_output(Vt) ->
    gen_server:call(Vt, clear_output).

init({Width, Height}) ->
    {ok, #state{
        columns = Width,
        rows = Height,
        on_input = nil,
        on_resize = nil,
        output = []
    }}.

handle_call({terminal_start, OnInput, OnResize}, _From, State) ->
    {reply, ok, State#state{on_input = OnInput, on_resize = OnResize}};
handle_call(terminal_stop, _From, State) ->
    {reply, ok, State#state{on_input = nil, on_resize = nil}};
handle_call({terminal_write, Data}, _From, State) ->
    {reply, ok, State#state{output = [Data | State#state.output]}};
handle_call(terminal_columns, _From, State) ->
    {reply, State#state.columns, State};
handle_call(terminal_rows, _From, State) ->
    {reply, State#state.rows, State};
handle_call(terminal_kitty_protocol_active, _From, State) ->
    {reply, false, State};
handle_call({terminal_set_progress, Active}, _From, State) ->
    Data =
        case Active of
            true -> <<"\e]9;4;3", 7>>;
            false -> <<"\e]9;4;0", 7>>
        end,
    {reply, ok, State#state{output = [Data | State#state.output]}};
handle_call({inject_input, Data}, _From, State) ->
    case State#state.on_input of
        OnInput when is_function(OnInput) -> OnInput(Data);
        nil -> ok
    end,
    {reply, ok, State};
handle_call({resize, Width, Height}, _From, State) ->
    State1 = State#state{columns = Width, rows = Height},
    case State1#state.on_resize of
        OnResize when is_function(OnResize) -> OnResize();
        nil -> ok
    end,
    {reply, ok, State1};
handle_call(get_output, _From, State) ->
    Output = iolist_to_binary(lists:reverse(State#state.output)),
    {reply, Output, State};
handle_call(clear_output, _From, State) ->
    {reply, ok, State#state{output = []}}.

handle_cast(_Msg, State) ->
    {noreply, State}.
