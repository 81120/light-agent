-module(pi_write_file).

-export([create/0, create/1]).

-spec create() -> pi_tool:tool().
-spec create(nil | binary()) -> pi_tool:tool().

create() ->
    create(nil).

create(Cwd) ->
    pi_tool:build(
        <<"write_file">>,
        <<"Create or overwrite a UTF-8 text file. Parent directories must exist.">>,
        pi_schema:obj(
            [
                {<<"path">>,
                    pi_schema:str([{description, <<"Path to the file">>}])},
                {<<"content">>,
                    pi_schema:str([{description, <<"Full file contents">>}])}
            ],
            [{required, [<<"path">>, <<"content">>]}]
        ),
        fun(Context) ->
            Args = maps:get(args, Context),
            Path = pi_tool_helpers:string_arg(Args, <<"path">>),
            Content = pi_tool_helpers:string_arg(Args, <<"content">>),
            write_file(pi_tool_helpers:resolve(Cwd, Path), Content),
            Bytes = byte_size(Content),
            pi_tool:text(
                <<"Wrote ", (integer_to_binary(Bytes))/binary, " bytes to ",
                    Path/binary>>,
                [{details, #{<<"path">> => Path, <<"bytes">> => Bytes}}]
            )
        end,
        [{label, <<"Write file">>}]
    ).

write_file(Path, Content) ->
    case file:write_file(Path, Content) of
        ok ->
            ok;
        {error, Reason} ->
            erlang:error(
                io_lib:format("could not write ~ts: ~p", [Path, Reason])
            )
    end.
