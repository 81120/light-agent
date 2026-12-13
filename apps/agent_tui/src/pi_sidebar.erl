-module(pi_sidebar).

-export([
    init/0, init/1,
    new/2, new/3,
    render/3,
    format_tokens/1,
    percent_used/2,
    format_cost/1
]).

-spec init() -> map().
-spec init([{atom(), term()}]) -> map().
-spec new(pi_tui:tui(), fun((pi_env:env()) -> map())) ->
    pi_component:component().
-spec new(pi_tui:tui(), fun((pi_env:env()) -> map()), [{atom(), term()}]) ->
    pi_component:component().
-spec render(map(), integer(), pi_env:env()) -> {[binary()], map()}.
-spec format_tokens(non_neg_integer()) -> binary().
-spec percent_used(non_neg_integer(), non_neg_integer()) -> non_neg_integer().
-spec format_cost(float()) -> binary().

init() ->
    init([]).

init(Opts) ->
    #{
        padding_x => opt(padding_x, Opts, 2),
        padding_y => opt(padding_y, Opts, 1),
        get_data => fetch(get_data, Opts)
    }.

new(Tui, GetData) ->
    new(Tui, GetData, []).

new(Tui, GetData, Opts) ->
    Merged = [
        {get_data, GetData} | [P || P <- Opts, element(1, P) =/= get_data]
    ],
    pi_tui:register(Tui, ?MODULE, Merged).

render(State, Width0, Env) ->
    Width = max(1, Width0),
    PaddingX = maps:get(padding_x, State),
    ContentWidth = max(1, Width - PaddingX * 2),
    Data = (maps:get(get_data, State))(Env),
    Left = binary:copy(<<" ">>, PaddingX),
    RenderLine =
        fun(Text) ->
            pad_line(
                <<Left/binary, (trunc_line(Text, ContentWidth))/binary>>, Width
            )
        end,
    TitleText =
        case string:trim(maps:get(title, Data)) of
            <<>> -> <<"New session">>;
            T -> T
        end,
    Title = lists:sublist(
        pi_wrap:wrap_text_with_ansi(pi_theme:bold(TitleText), ContentWidth), 3
    ),
    Percent = percent_used(
        maps:get(context_tokens, Data), maps:get(context_window, Data)
    ),
    Tools = maps:get(tools, Data),
    Shown = lists:sublist(Tools, 6),
    Extra = length(Tools) - length(Shown),
    Bullet = <<16#25CF/utf8, " ">>,
    ToolRows0 =
        [<<(pi_theme:green(Bullet))/binary, Name/binary>> || Name <- Shown] ++
            case Extra > 0 of
                true ->
                    [
                        pi_theme:dim(
                            <<"+", (integer_to_binary(Extra))/binary, " more">>
                        )
                    ];
                false ->
                    []
            end,
    ToolRows =
        case ToolRows0 of
            [] -> [pi_theme:dim(<<"none">>)];
            Rows -> Rows
        end,
    SessionLine =
        case string:trim(maps:get(session, Data)) of
            <<>> -> [];
            _ -> [RenderLine(pi_theme:dim(maps:get(session, Data)))]
        end,
    Body =
        [RenderLine(T) || T <- Title] ++
            [
                RenderLine(<<>>),
                RenderLine(pi_theme:bold(<<"Context">>)),
                RenderLine(<<
                    (format_tokens(maps:get(context_tokens, Data)))/binary,
                    (pi_theme:dim(<<" tokens">>))/binary
                >>),
                RenderLine(<<
                    (integer_to_binary(Percent))/binary,
                    (pi_theme:dim(<<"% used">>))/binary
                >>),
                RenderLine(<<
                    (format_cost(maps:get(cost_usd, Data)))/binary,
                    (pi_theme:dim(<<" spent">>))/binary
                >>),
                RenderLine(<<>>),
                RenderLine(pi_theme:bold(<<"Session">>))
            ] ++
            SessionLine ++
            [
                RenderLine(<<>>),
                RenderLine(pi_theme:bold(<<"Tools">>))
            ] ++
            [RenderLine(T) || T <- ToolRows] ++
            [
                RenderLine(<<>>),
                RenderLine(pi_theme:bold(<<"Workspace">>)),
                RenderLine(pi_theme:dim(maps:get(workspace, Data))),
                RenderLine(<<>>),
                RenderLine(<<
                    (pi_theme:accent(<<"/help">>))/binary,
                    (pi_theme:dim(<<" view docs">>))/binary
                >>),
                RenderLine(<<>>),
                RenderLine(<<
                    (pi_theme:green(Bullet))/binary,
                    (pi_theme:dim(
                        <<"baymax ", (maps:get(version, Data))/binary>>
                    ))/binary
                >>),
                RenderLine(<<>>)
            ],
    Top = lists:duplicate(maps:get(padding_y, State), RenderLine(<<>>)),
    {Top ++ Body, State}.

format_tokens(N) ->
    case true of
        _ when N >= 1000000 ->
            <<(float_to_binary(N / 1000000, [{decimals, 1}]))/binary, "M">>;
        _ when N >= 1000 ->
            <<(float_to_binary(N / 1000, [{decimals, 1}]))/binary, "K">>;
        _ ->
            integer_to_binary(N)
    end.

percent_used(_Tokens, ContextWindow) when ContextWindow =< 0 ->
    0;
percent_used(Tokens, ContextWindow) ->
    (Tokens * 100) div ContextWindow.

format_cost(Cost) ->
    <<"$", (float_to_binary(Cost, [{decimals, 2}]))/binary>>.

pad_line(Line, Width) ->
    Visible = pi_utils:visible_width(Line),
    case Visible >= Width of
        true -> Line;
        false -> <<Line/binary, (binary:copy(<<" ">>, Width - Visible))/binary>>
    end.

trunc_line(Line, Width) ->
    case pi_utils:visible_width(Line) =< Width of
        true ->
            Line;
        false ->
            pi_truncate:truncate_to_width(Line, Width, [
                {ellipsis, <<16#2026/utf8>>}
            ])
    end.

fetch(Key, Opts) ->
    case lists:keyfind(Key, 1, Opts) of
        {Key, Value} -> Value;
        false -> erlang:error({missing_option, Key})
    end.

opt(Key, Opts, Default) ->
    case lists:keyfind(Key, 1, Opts) of
        {Key, Value} -> Value;
        false -> Default
    end.
