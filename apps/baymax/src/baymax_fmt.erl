-module(baymax_fmt).

-export([
    accent/1,
    dim/1,
    green/1,
    red/1,
    yellow/1,
    blue/1,
    format_duration/1,
    format_short_duration/1,
    abbreviate_home/1
]).

-spec accent(binary()) -> binary().
-spec dim(binary()) -> binary().
-spec green(binary()) -> binary().
-spec red(binary()) -> binary().
-spec yellow(binary()) -> binary().
-spec blue(binary()) -> binary().
-spec format_duration(number()) -> binary().
-spec format_short_duration(number()) -> binary().
-spec abbreviate_home(binary()) -> binary().

accent(S) -> pi_theme:accent(S).
dim(S) -> pi_theme:dim(S).
green(S) -> pi_theme:green(S).
red(S) -> pi_theme:red(S).
yellow(S) -> pi_theme:yellow(S).
blue(S) -> pi_theme:blue(S).

format_duration(Seconds) ->
    Total = max(0, round(Seconds)),
    case Total < 60 of
        true ->
            <<(integer_to_binary(Total))/binary, "s">>;
        false ->
            SecondsPart = iolist_to_binary(
                io_lib:format("~2..0b", [Total rem 60])
            ),
            <<
                (integer_to_binary(Total div 60))/binary,
                "m ",
                SecondsPart/binary,
                "s"
            >>
    end.

format_short_duration(Seconds) ->
    case Seconds < 10.0 of
        true -> iolist_to_binary(io_lib:format("~.1fs", [Seconds]));
        false -> format_duration(Seconds)
    end.

abbreviate_home(Path) ->
    case os:getenv("HOME") of
        false ->
            Path;
        Home0 ->
            Home = list_to_binary(Home0),
            case Path =:= Home of
                true ->
                    <<"~">>;
                false ->
                    Prefix = <<Home/binary, "/">>,
                    case starts_with(Path, Prefix) of
                        true ->
                            <<"~/",
                                (binary_part(
                                    Path,
                                    byte_size(Prefix),
                                    byte_size(Path) - byte_size(Prefix)
                                ))/binary>>;
                        false ->
                            Path
                    end
            end
    end.

starts_with(Bin, Prefix) ->
    byte_size(Bin) >= byte_size(Prefix) andalso
        binary_part(Bin, 0, byte_size(Prefix)) =:= Prefix.
