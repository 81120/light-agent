-module(acp_updates).

-export([
    user_message_chunk/1,
    user_message_chunk/2,
    agent_message_chunk/1,
    agent_message_chunk/2,
    agent_thought_chunk/1,
    agent_thought_chunk/2,
    with_message_id/2,
    plan_update/1,
    plan_update/2,
    plan_removed/1,
    current_mode_update/1,
    config_option_update/1,
    session_info_update/1,
    usage_update/2,
    usage_update/3,
    available_commands_update/1,
    notice_update/2,
    notice_update/3,
    terminal_content/1,
    auth_status_update/1,
    elicitation_form_params/3,
    elicitation_url_params/4,
    compaction_update/2,
    compaction_update/3,
    compaction_summary_chunk/2,
    subagent_update/2,
    session_message/2,
    session_message_chunk/2,
    session_content/1
]).

-spec user_message_chunk(binary()) -> map().
-spec user_message_chunk(binary(), binary() | nil) -> map().
-spec agent_message_chunk(binary()) -> map().
-spec agent_message_chunk(binary(), binary() | nil) -> map().
-spec agent_thought_chunk(binary()) -> map().
-spec agent_thought_chunk(binary(), binary() | nil) -> map().
-spec with_message_id(map(), binary() | nil) -> map().
-spec plan_update([map()]) -> map().
-spec plan_update(binary(), map()) -> map().
-spec plan_removed(binary()) -> map().
-spec current_mode_update(binary()) -> map().
-spec config_option_update([map()]) -> map().
-spec session_info_update(map()) -> map().
-spec usage_update(non_neg_integer(), non_neg_integer()) -> map().
-spec usage_update(non_neg_integer(), non_neg_integer(), map()) -> map().
-spec available_commands_update([map()]) -> map().
-spec notice_update(binary(), binary()) -> map().
-spec notice_update(binary(), binary(), binary() | nil) -> map().
-spec terminal_content(binary()) -> map().
-spec auth_status_update(map()) -> map().
-spec elicitation_form_params(binary(), binary(), map()) -> map().
-spec elicitation_url_params(binary(), binary(), binary(), binary()) -> map().
-spec compaction_update(binary(), binary()) -> map().
-spec compaction_update(binary(), binary(), map()) -> map().
-spec compaction_summary_chunk(binary(), map()) -> map().
-spec subagent_update(binary(), map()) -> map().
-spec session_message(binary(), map()) -> map().
-spec session_message_chunk(binary(), map()) -> map().
-spec session_content(binary()) -> map().

user_message_chunk(Text) ->
    #{
        <<"sessionUpdate">> => <<"user_message_chunk">>,
        <<"content">> => acp_protocol:text_content(Text)
    }.

user_message_chunk(Text, MessageId) ->
    with_message_id(user_message_chunk(Text), MessageId).

agent_message_chunk(Delta) ->
    #{
        <<"sessionUpdate">> => <<"agent_message_chunk">>,
        <<"content">> => acp_protocol:text_content(Delta)
    }.

agent_message_chunk(Delta, MessageId) ->
    with_message_id(agent_message_chunk(Delta), MessageId).

agent_thought_chunk(Delta) ->
    #{
        <<"sessionUpdate">> => <<"agent_thought_chunk">>,
        <<"content">> => acp_protocol:text_content(Delta)
    }.

agent_thought_chunk(Delta, MessageId) ->
    with_message_id(agent_thought_chunk(Delta), MessageId).

with_message_id(Update, nil) ->
    Update;
with_message_id(Update, MessageId) when is_binary(MessageId) ->
    Update#{<<"messageId">> => MessageId}.

plan_update(Entries) ->
    #{
        <<"sessionUpdate">> => <<"plan">>,
        <<"entries">> => Entries
    }.

plan_update(PlanId, Plan) when is_binary(PlanId), is_map(Plan) ->
    #{
        <<"sessionUpdate">> => <<"plan_update">>,
        <<"plan">> => Plan#{<<"planId">> => PlanId}
    }.

plan_removed(PlanId) ->
    #{
        <<"sessionUpdate">> => <<"plan_removed">>,
        <<"planId">> => PlanId
    }.

current_mode_update(ModeId) ->
    #{
        <<"sessionUpdate">> => <<"current_mode_update">>,
        <<"currentModeId">> => ModeId
    }.

config_option_update(Options) ->
    #{
        <<"sessionUpdate">> => <<"config_option_update">>,
        <<"configOptions">> => Options
    }.

session_info_update(Fields) ->
    maps:merge(#{<<"sessionUpdate">> => <<"session_info_update">>}, Fields).

usage_update(Used, Size) ->
    #{
        <<"sessionUpdate">> => <<"usage_update">>,
        <<"used">> => Used,
        <<"size">> => Size
    }.

usage_update(Used, Size, Cost) ->
    (usage_update(Used, Size))#{<<"cost">> => Cost}.

available_commands_update(Commands) ->
    #{
        <<"sessionUpdate">> => <<"available_commands_update">>,
        <<"availableCommands">> => Commands
    }.

notice_update(Severity, Title) ->
    #{
        <<"sessionUpdate">> => <<"notice">>,
        <<"severity">> => Severity,
        <<"title">> => Title
    }.

notice_update(Severity, Title, Description) when is_binary(Description) ->
    (notice_update(Severity, Title))#{<<"description">> => Description};
notice_update(Severity, Title, _Description) ->
    notice_update(Severity, Title).

terminal_content(TerminalId) ->
    #{<<"type">> => <<"terminal">>, <<"terminalId">> => TerminalId}.

auth_status_update(Status) ->
    Status.

elicitation_form_params(SessionId, Message, RequestedSchema) ->
    #{
        <<"sessionId">> => SessionId,
        <<"mode">> => <<"form">>,
        <<"message">> => Message,
        <<"requestedSchema">> => RequestedSchema
    }.

elicitation_url_params(SessionId, ElicitationId, Url, Message) ->
    #{
        <<"sessionId">> => SessionId,
        <<"mode">> => <<"url">>,
        <<"elicitationId">> => ElicitationId,
        <<"url">> => Url,
        <<"message">> => Message
    }.

compaction_update(CompactionId, Status) ->
    compaction_update(CompactionId, Status, #{}).

compaction_update(CompactionId, Status, Fields) ->
    maps:merge(Fields, #{
        <<"sessionUpdate">> => <<"compaction_update">>,
        <<"compactionId">> => CompactionId,
        <<"status">> => Status
    }).

compaction_summary_chunk(CompactionId, Content) ->
    #{
        <<"sessionUpdate">> => <<"compaction_summary_chunk">>,
        <<"compactionId">> => CompactionId,
        <<"content">> => Content
    }.

subagent_update(ChildSessionId, Fields) ->
    maps:merge(Fields, #{
        <<"sessionUpdate">> => <<"subagent_update">>,
        <<"sessionId">> => ChildSessionId
    }).

session_message(MessageId, Fields) ->
    maps:merge(Fields, #{
        <<"sessionUpdate">> => <<"session_message">>,
        <<"messageId">> => MessageId
    }).

session_message_chunk(MessageId, Content) ->
    #{
        <<"sessionUpdate">> => <<"session_message_chunk">>,
        <<"messageId">> => MessageId,
        <<"content">> => Content
    }.

session_content(SessionId) ->
    #{<<"type">> => <<"session">>, <<"sessionId">> => SessionId}.
