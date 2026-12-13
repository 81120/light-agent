-module(baymax_flags).

-export([init/1]).

-spec init([{atom(), term()}]) -> map().

init(Opts) ->
    #{
        session_start => opt(session_start, Opts, 0.0),
        session_title => opt(session_title, Opts, <<"New session">>),
        is_responding => opt(is_responding, Opts, false),
        show_thought_record => opt(show_thought_record, Opts, false),
        palette_open => opt(palette_open, Opts, false)
    }.

opt(Key, Opts, Default) ->
    case lists:keyfind(Key, 1, Opts) of
        {Key, Value} -> Value;
        false -> Default
    end.
