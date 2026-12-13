-module(pi_bash).

-export([create/0, create/1]).

-spec create() -> pi_tool:tool().
-spec create(nil | binary()) -> pi_tool:tool().

-define(MAX_OUTPUT, 50000).

create() ->
    create(nil).

create(Cwd) ->
    pi_tool:build(
        <<"bash">>,
        <<"Run a command with sh -c and return combined stdout/stderr. Commands run in the ",
            "agent's working directory.">>,
        pi_schema:obj(
            [
                {<<"command">>,
                    pi_schema:str([
                        {description, <<"Shell command to execute">>}
                    ])}
            ],
            [{required, [<<"command">>]}]
        ),
        fun(Context) ->
            Command = pi_tool_helpers:string_arg(
                maps:get(args, Context), <<"command">>
            ),
            run(Command, Cwd)
        end,
        [{label, <<"Run shell command">>}]
    ).

run(Command, Cwd) ->
    OutPath = tmp_path(),
    ErrPath = tmp_path(),
    Marker =
        <<"pi_status_",
            (integer_to_binary(erlang:unique_integer([positive])))/binary>>,
    Script =
        <<"exec >", (shell_quote(OutPath))/binary, " 2>",
            (shell_quote(ErrPath))/binary, " < /dev/null\n", Command/binary,
            "\nprintf '", Marker/binary, "%d' $?\n">>,
    Status = system_sh(Script, Cwd),
    Out = read_file(OutPath),
    Err = read_file(ErrPath),
    _ = file:delete(OutPath),
    _ = file:delete(ErrPath),
    {ExitCode, OutTrimmed} = classify(Status, Out, Marker),
    Output0 =
        case true of
            _ when Err =:= <<>> -> OutTrimmed;
            _ when OutTrimmed =:= <<>> -> Err;
            _ -> <<OutTrimmed/binary, "\n", Err/binary>>
        end,
    Output =
        case byte_size(Output0) > ?MAX_OUTPUT of
            true ->
                <<
                    (binary_part(Output0, 0, ?MAX_OUTPUT))/binary,
                    "\n[output truncated at 50000 characters]"
                >>;
            false ->
                Output0
        end,
    case true of
        _ when ExitCode =:= signaled ->
            pi_tool:text(
                <<"Command was killed by signal ",
                    (integer_to_binary(Status - 128))/binary, "\n",
                    Output/binary>>,
                [{is_error, true}]
            );
        _ when ExitCode =:= 0 ->
            Text =
                case Output of
                    <<>> -> <<"(no output)">>;
                    _ -> Output
                end,
            pi_tool:text(
                Text,
                [{details, #{<<"exit_code">> => 0, <<"command">> => Command}}]
            );
        _ ->
            pi_tool:text(
                <<"Command exited with code ",
                    (integer_to_binary(ExitCode))/binary, "\n", Output/binary>>,
                [
                    {details, #{
                        <<"exit_code">> => ExitCode, <<"command">> => Command
                    }},
                    {is_error, true}
                ]
            )
    end.

system_sh(Script, Cwd) ->
    Sh = os:find_executable("sh"),
    BaseOpts = [
        binary,
        exit_status,
        stderr_to_stdout,
        {args, ["-c", binary_to_list(Script)]}
    ],
    Opts =
        case Cwd of
            nil -> BaseOpts;
            _ -> [{cd, binary_to_list(Cwd)} | BaseOpts]
        end,
    Port = open_port({spawn_executable, Sh}, Opts),
    port_status(Port).

port_status(Port) ->
    receive
        {Port, {exit_status, Status}} ->
            Status;
        {Port, {data, _Data}} ->
            port_status(Port);
        {'EXIT', Port, _Reason} ->
            0
    after infinity ->
        0
    end.

classify(Status, Out, Marker) ->
    case binary:match(Out, Marker) of
        {Pos, _Len} ->
            Rest = binary_part(
                Out,
                Pos + byte_size(Marker),
                byte_size(Out) - Pos - byte_size(Marker)
            ),
            Code = binary_to_integer(Rest),
            {Code, binary_part(Out, 0, Pos)};
        nomatch when Status >= 128 ->
            {signaled, Out};
        nomatch ->
            {Status, Out}
    end.

read_file(Path) ->
    case file:read_file(Path) of
        {ok, Bin} -> Bin;
        {error, _Reason} -> <<>>
    end.

tmp_path() ->
    filename:join(
        tmp_dir(),
        <<"pi_bash_",
            (integer_to_binary(erlang:unique_integer([positive])))/binary>>
    ).

tmp_dir() ->
    case first_env(["TMPDIR", "TMP", "TEMP"]) of
        false -> <<"/tmp">>;
        Value -> list_to_binary(Value)
    end.

first_env([]) ->
    false;
first_env([Name | Rest]) ->
    case os:getenv(Name) of
        false -> first_env(Rest);
        "" -> first_env(Rest);
        Value -> Value
    end.

shell_quote(Path) ->
    <<"'", (binary:replace(Path, <<"'">>, <<"'\\''">>, [global]))/binary, "'">>.
