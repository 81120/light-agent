-module(pi_message).
-compile({no_auto_import, [now/0]}).

-export([
    now/0,
    system/1, system/2,
    user/1, user/2,
    user_parts/1, user_parts/2,
    assistant_text/1, assistant_text/2,
    custom/2, custom/3,
    tool_call/4,
    role/1,
    text/1,
    tool_calls/1,
    default_convert_to_llm/1,
    type/1
]).

-export_type([
    message/0,
    system_message/0,
    user_message/0,
    assistant_message/0,
    tool_result_message/0,
    custom_message/0,
    content_part/0,
    tool_call/0,
    stop_reason/0,
    timestamp/0,
    option/0
]).

-type timestamp() :: float().
-type text_part() :: {text, binary()}.
-type thinking_part() :: {thinking, binary(), binary() | nil}.
-type image_part() :: {image, binary(), binary()}.
-type audio_part() :: {audio, binary(), binary()}.
-type tool_call_part() :: {tool_call, tool_call()}.
-type content_part() ::
    text_part()
    | thinking_part()
    | image_part()
    | audio_part()
    | tool_call_part().
-type stop_reason() :: stop | tool_use | length | error | aborted | pending.

-type tool_call() :: #{
    call_id := binary(),
    name := binary(),
    arguments := map(),
    arguments_error := binary() | nil
}.

-type system_message() :: #{
    type := system,
    content := binary(),
    timestamp := timestamp()
}.

-type user_message() :: #{
    type := user,
    content := [content_part()],
    timestamp := timestamp()
}.

-type assistant_message() :: #{
    type := assistant,
    content := [content_part()],
    api := binary(),
    provider := binary(),
    model := binary(),
    usage := pi_usage:usage(),
    stop_reason := stop_reason(),
    error_message := binary() | nil,
    timestamp := timestamp()
}.

-type tool_result_message() :: #{
    type := tool_result,
    tool_call_id := binary(),
    tool_name := binary(),
    content := [content_part()],
    details := term(),
    is_error := boolean(),
    timestamp := timestamp(),
    duration_ms := non_neg_integer() | nil
}.

-type custom_message() :: #{
    type := custom,
    kind := binary(),
    payload := json:encode_value(),
    timestamp := timestamp()
}.

-type message() ::
    system_message()
    | user_message()
    | assistant_message()
    | tool_result_message()
    | custom_message().

-type option() :: {atom(), term()}.

-spec now() -> timestamp().
-spec system(binary()) -> system_message().
-spec system(binary(), timestamp()) -> system_message().
-spec user(binary()) -> user_message().
-spec user(binary(), timestamp()) -> user_message().
-spec user_parts([content_part()]) -> user_message().
-spec user_parts([content_part()], timestamp()) -> user_message().
-spec assistant_text(binary()) -> assistant_message().
-spec assistant_text(binary(), [option()]) -> assistant_message().
-spec custom(binary(), json:encode_value()) -> custom_message().
-spec custom(binary(), json:encode_value(), timestamp()) ->
    custom_message().
-spec tool_call(binary(), binary(), map(), binary() | nil) -> tool_call().
-spec type(message()) -> system | user | assistant | tool_result | custom.
-spec role(message()) -> binary().
-spec text(message()) -> binary().
-spec tool_calls([content_part()]) -> [tool_call()].
-spec default_convert_to_llm([message()]) -> [message()].

now() ->
    erlang:system_time(microsecond) / 1000000.

system(Content) ->
    system(Content, now()).

system(Content, Timestamp) ->
    #{type => system, content => Content, timestamp => Timestamp}.

user(Text) ->
    user(Text, now()).

user(Text, Timestamp) ->
    #{type => user, content => [{text, Text}], timestamp => Timestamp}.

user_parts(Parts) ->
    user_parts(Parts, now()).

user_parts(Parts, Timestamp) ->
    #{type => user, content => Parts, timestamp => Timestamp}.

assistant_text(Text) ->
    assistant_text(Text, []).

assistant_text(Text, Opts) ->
    #{
        type => assistant,
        content => [{text, Text}],
        api => or_default(opt(api, Opts, nil), <<"unknown">>),
        provider => or_default(opt(provider, Opts, nil), <<"unknown">>),
        model => or_default(opt(model, Opts, nil), <<"unknown">>),
        usage => or_default(opt(usage, Opts, nil), pi_usage:empty()),
        stop_reason => or_default(opt(stop_reason, Opts, nil), stop),
        error_message => opt(error_message, Opts, nil),
        timestamp => or_default(opt(timestamp, Opts, nil), now())
    }.

custom(Kind, Payload) ->
    custom(Kind, Payload, now()).

custom(Kind, Payload, Timestamp) ->
    #{type => custom, kind => Kind, payload => Payload, timestamp => Timestamp}.

tool_call(CallId, Name, Arguments, ArgumentsError) ->
    #{
        call_id => CallId,
        name => Name,
        arguments => Arguments,
        arguments_error => ArgumentsError
    }.

type(#{type := Type}) -> Type.

role(#{type := Type}) when Type =:= system -> <<"system">>;
role(#{type := Type}) when Type =:= user -> <<"user">>;
role(#{type := Type}) when Type =:= assistant -> <<"assistant">>;
role(#{type := Type}) when Type =:= tool_result -> <<"tool_result">>;
role(#{type := custom, kind := Kind}) -> Kind.

text(#{type := system, content := Content}) ->
    Content;
text(#{type := Type, content := Content}) when
    Type =:= user;
    Type =:= assistant;
    Type =:= tool_result
->
    content_text(Content);
text(#{type := custom, payload := Payload}) ->
    iolist_to_binary(json:encode(Payload)).

tool_calls(Content) ->
    [Call || {tool_call, Call} <- Content].

default_convert_to_llm(Messages) ->
    [M || M <- Messages, maps:get(type, M, undefined) =/= custom].

content_text(Parts) ->
    iolist_to_binary([T || {text, T} <- Parts]).

or_default(nil, Default) -> Default;
or_default(false, Default) -> Default;
or_default(Value, _Default) -> Value.

opt(Key, Opts, Default) ->
    case lists:keyfind(Key, 1, Opts) of
        {Key, Value} -> Value;
        false -> Default
    end.
