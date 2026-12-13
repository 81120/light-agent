-module(qwen_port).

-export([call/1, available/0]).

-spec call(map()) -> {ok, map()} | {error, term()}.
-spec available() -> boolean().

available() ->
    is_list(helper()).

call(Payload) ->
    case helper() of
        false ->
            {error, no_helper};
        Helper ->
            Port = open_port({spawn_executable, Helper}, [
                binary, {packet, 4}, exit_status
            ]),
            port_command(Port, iolist_to_binary(json:encode(Payload))),
            Result =
                receive
                    {Port, {data, Data}} ->
                        try
                            {ok, json:decode(Data)}
                        catch
                            _:_ -> {error, bad_response}
                        end;
                    {Port, {exit_status, Status}} ->
                        {error, {exit, Status}}
                after 600000 ->
                    {error, timeout}
                end,
            try
                port_close(Port)
            catch
                _:_ -> ok
            end,
            Result
    end.

helper() ->
    case os:getenv("QWEN_INFERENCE_HELPER") of
        false -> false;
        "" -> false;
        Path -> Path
    end.
