-module(pi_tool).

-export([build/4, build/5, text/1, text/2, result/5]).

-export_type([tool/0, context/0, result/0, execution_mode/0]).

-type execution_mode() :: sequential | parallel | nil.

-type tool() :: #{
    name := binary(),
    label := binary(),
    description := binary(),
    parameters := map(),
    execute := fun((context()) -> result()),
    execution_mode := execution_mode()
}.

-type context() :: #{
    tool_call_id := binary(),
    args := map(),
    signal := pi_signal:signal(),
    on_update := fun((result()) -> any())
}.

-type result() :: #{
    parts := [pi_message:content_part()],
    details := term(),
    structured_content := term(),
    is_error := boolean(),
    terminate := boolean()
}.

-spec build(binary(), binary(), map(), fun((context()) -> result())) -> tool().
-spec build(
    binary(),
    binary(),
    map(),
    fun((context()) -> result()),
    [{atom(), term()}]
) -> tool().
-spec text(binary()) -> result().
-spec text(binary(), [{atom(), term()}]) -> result().
-spec result([pi_message:content_part()], term(), term(), boolean(), boolean()) ->
    result().

build(Name, Description, Parameters, Execute) ->
    build(Name, Description, Parameters, Execute, []).

build(Name, Description, Parameters, Execute, Opts) ->
    #{
        name => Name,
        label => or_default(opt(label, Opts, nil), Name),
        description => Description,
        parameters => Parameters,
        execute => Execute,
        execution_mode => opt(execution_mode, Opts, nil)
    }.

text(Text) ->
    text(Text, []).

text(Text, Opts) ->
    #{
        parts => [{text, Text}],
        details => opt(details, Opts, nil),
        structured_content => opt(structured_content, Opts, nil),
        is_error => or_default(opt(is_error, Opts, nil), false),
        terminate => or_default(opt(terminate, Opts, nil), false)
    }.

result(Parts, Details, StructuredContent, IsError, Terminate) ->
    #{
        parts => Parts,
        details => Details,
        structured_content => StructuredContent,
        is_error => IsError,
        terminate => Terminate
    }.

or_default(nil, Default) -> Default;
or_default(false, Default) -> Default;
or_default(Value, _Default) -> Value.

opt(Key, Opts, Default) ->
    case lists:keyfind(Key, 1, Opts) of
        {Key, Value} -> Value;
        false -> Default
    end.
