# pi (Erlang)

A native Erlang/OTP port of
[`@earendil-works/pi-agent-core`](https://github.com/earendil-works/pi/tree/main/packages/agent):
an agent runtime and an ACP (Agent Client Protocol) server for clients
such as Zed.

It is a small, readable agent runtime rather than a full product:

- a typed transcript (`system`, `user`, `assistant`, `tool_result`, plus
  custom messages) as plain maps
- a streaming assistant protocol (`assistant_start` → `text_delta` →
  `toolcall_end` → `assistant_done`)
- a turn loop with tool execution, hooks, steering, follow-up queues, and
  early termination
- sequential and parallel tool execution in supervised tasks
- a stateful `pi_agent` GenServer with async runs, event subscription,
  queueing, and cooperative abort
- an OpenAI-compatible streaming provider
- filesystem/search/shell tools (`read_file`, `write_file`, `list_files`, `search_code`, `bash`)
- an ACP (Agent Client Protocol v1) stdio server (`baymax` /
  `baymax --acp`) for clients such as Zed's agent panel: persisted
  sessions, full session lifecycle, modes/config options, MCP stdio +
  Streamable HTTP tools, client fs/terminal/permission/elicitation
  bridging, plans, notices, slash commands, compaction, and subagent
  child sessions; the reusable protocol and connection library lives in
  the standalone `acp` app; there is no built-in terminal UI
- a local Qwen3 embedding/reranking client (`qwen`): Hugging Face Hub
  cache reuse plus a length-prefixed JSON port to an external inference
  helper
- 123 eunit tests: 19 agent-runtime, 5 LLM, 33 ACP, 49 baymax, 17 qwen
- pure Erlang/OTP; the runtime uses only OTP standard libraries
  (built-in `json`, `inets`/`httpc`, `gen_server`, `ssl`, `atomics`)

## Quick start

Requires Erlang/OTP 29 (rebar3 declares `minimum_otp_vsn` 27 and the code
targets 29).

Configuration is read from the environment and, as a fallback, from a
`.env` file in the working directory (real environment variables win).
The original `.env` is not committed — create your own:

```sh
# .env
API_KEY=sk-...
MODEL=gpt-4.1-mini
# optional; an API root or a full .../chat/completions URL:
BASE_URL=https://api.openai.com/v1
# optional; enables the `web_search` tool (Tavily):
TAVILY_API_KEY=tvly-...
```

(`OPENAI_API_KEY`, `PI_MODEL` and `OPENAI_BASE_URL` are also accepted.)

```sh
rebar3 compile
rebar3 eunit
rebar3 fmt -w         # erlfmt, print width 80
rebar3 lint           # Elvis: naming, complexity, structure, best practices
elp eqwalize-all --no-connect  # eqWAlizer static type check (needs a JRE/JDK on PATH or JAVA_HOME)
rebar3 shell          # then: baymax:main([])  (ACP over stdio)
# build the escript and run the ACP agent over stdio
# (newline-delimited JSON-RPC 2.0):
rebar3 escriptize && _build/default/bin/baymax
# `--acp` and `acp` are accepted as aliases:
_build/default/bin/baymax --acp
```

Baymax has no built-in terminal UI; use an ACP client such as Zed's
agent panel.

To use baymax from Zed's agent panel, register a custom agent server:

```json
"agent_servers": {
  "baymax": {
    "type": "custom",
    "command": "/path/to/pi/_build/default/bin/baymax",
    "args": ["--acp"]
  }
}
```

ACP inherits the environment of the client process; the server also
reads `.env` from its working directory (the session workspace). If the
client launches the agent from another workspace, export the variables in
the client environment or source the repo `.env` in a wrapper command.

The local Qwen models require an external inference helper (MLX/ONNX)
whose executable path is given by `QWEN_INFERENCE_HELPER`; without it
`qwen_port:available/0` is `false`, `qwen_model` calls raise
`{qwen_port, no_helper}`, and the integration tests skip.

The `search_code` tool uses ripgrep (`rg`) from `RG_BIN`, `PATH`, or common
install locations (`/opt/homebrew/bin/rg`, `/usr/local/bin/rg`, `/usr/bin/rg`).

## Project layout

```
.
├── rebar.config          # rebar3 umbrella: five apps under apps/
├── config/sys.config     # runtime config
└── apps/
    ├── acp/              # standalone Agent Client Protocol server library
    │   ├── acp.erl             # stdio runner + public API for agents
    │   ├── acp_conn.erl        # JSON-RPC connection, sessions/children, client calls
    │   ├── acp_handler.erl     # agent callback behaviour + dispatch
    │   ├── acp_protocol.erl    # pure ACP validation + conversion
    │   └── acp_updates.erl     # session update/notification constructors
    ├── agent_core/       # fundamental agent building blocks (src/*.erl)
    │   ├── pi_message.erl      # transcript maps + constructors
    │   ├── pi_tool.erl         # tool maps (name, label, parameters, execute)
    │   ├── pi_json_schema.erl  # small JSON Schema validator for tool args
    │   ├── pi_schema.erl       # JSON Schema builders for tool definitions
    │   ├── pi_agent.erl        # stateful Agent GenServer (async prompt/abort)
    │   ├── pi_loop.erl         # the turn loop: scheduling, steering, hooks
    │   ├── pi_tool_runner.erl  # sequential/parallel tool execution
    │   ├── pi_signal.erl       # cooperative abort flag on :atomics
    │   ├── pi_builtin_tools.erl# assembles the default tool set
    │   ├── pi_task.erl         # proc_lib worker wrapper
    │   ├── pi_core_app.erl     # application callback
    │   ├── pi_core_sup.erl     # dynamic supervisor for prompt runs
    │   ├── pi_llm_context.erl  # messages + tools for one provider request
    │   ├── pi_model.erl        # model descriptor map
    │   ├── pi_usage.erl        # empty token usage
    │   ├── pi_tool_helpers.erl # shared arg access + path resolution
    │   ├── pi_read_file.erl
    │   ├── pi_write_file.erl
    │   ├── pi_list_files.erl   # directory listing + glob filter
    │   ├── pi_search_code.erl  # ripgrep code/symbol/text search
    │   └── pi_bash.erl
    ├── agent_llm/        # connects LLMs to the agent (depends on agent_core)
    │   ├── pi_dotenv.erl       # minimal .env loader (KEY=VALUE, comments)
    │   ├── pi_sse.erl          # incremental SSE line parser
    │   ├── pi_openai.erl       # streaming Chat Completions provider
    │   └── pi_openai_stream.erl# SSE accumulation, tool-call/usage mapping
    ├── baymax/           # ACP agent app (agent_core + agent_llm + acp)
    │   ├── baymax_config.erl       # env/.env → model + provider
    │   ├── baymax_tools.erl        # shared system prompt + tool assembly
    │   ├── baymax_web_search.erl   # Tavily web search (when key set)
    │   ├── baymax_mcp.erl          # MCP stdio + Streamable HTTP clients
    │   ├── baymax_subagent.erl     # child subagent sessions
    │   ├── baymax_ask_user.erl     # elicitation form tool
    │   ├── baymax_plan_tool.erl    # plan/plan_update tool
    │   ├── baymax_acp_handler.erl  # acp_handler callbacks + persistence
    │   ├── baymax_acp_session.erl  # per-session agent, commands, compaction
    │   ├── baymax_acp_format.erl   # transcript/tool → ACP update formatting
    │   ├── baymax_acp_tools.erl    # ACP fs/terminal/permission bridging
    │   ├── baymax_session_store.erl # persisted ACP session JSON store
    │   └── baymax.erl              # escript entry + acp:run setup (--acp)
    └── qwen/             # local Qwen3 embedding + reranking client
        ├── qwen_hub.erl         # HF Hub cache layout, locate/ensure
        ├── qwen_safetensors.erl # safetensors header parse + tensor load
        ├── qwen_tokenizer.erl   # byte-level BPE (NFC, pretokenizer, merges)
        ├── qwen_port.erl        # length-prefixed JSON port to the helper
        └── qwen_model.erl       # embed / rerank over the helper
```

`agent_core`'s application starts only `pi_core_sup`, a dynamic
supervisor for prompt runs and parallel tool tasks. The `Agent` itself is
a GenServer owning its messages, listeners, and queues; ACP connection
and session state live in `acp_conn` and `baymax_acp_session`. There is
no ETS or shared mutable state anywhere.

## baymax

The `baymax` app is the ACP agent: it resolves the model provider from
the environment/.env and implements the `acp_handler` callbacks on top
of the standalone `acp` library. It has no built-in terminal UI; clients
such as Zed provide the interface over ACP.

- Tools: `read_file`, `write_file`, `list_files` (directory listing with
  glob filtering), `search_code` (ripgrep search for code/symbols/text
  with regex/literal, glob, type, whole-word, case and limit options;
  requires `rg`, configurable via `RG_BIN`), `bash` (client
  fs/terminal bridged when advertised), `web_search`, `ask_user` (form
  elicitation),
  `update_plan`, `delegate_task` (read-only child subagent), and MCP
  tools from client-configured stdio/HTTP MCP servers
  (`mcp__<server>__<tool>`).
- Session behavior: modes `ask/code/readonly`, config options `mode` and
  boolean `auto_approve`, `/help` `/status` `/compact` slash commands,
  usage updates, `auth/status` (without exposing credentials), and
  session notices (e.g. unavailable MCP servers).
- Persistence and lifecycle: transcripts, titles, and modes are stored
  as JSON under `$XDG_STATE_HOME/baymax/sessions` (`BAYMAX_SESSION_DIR`
  overrides); `session/load` replays history, while
  `resume/close/list/delete/set_title/options` are supported.
- Compaction: `/compact` summarizes the conversation through the model,
  replaces the agent context with the summary, reports compaction
  updates, and persists the compacted transcript.

## ACP

`baymax` (the escript default), `baymax --acp`, and `baymax acp` run
baymax as an Agent Client Protocol v1 server over stdin/stdout, one
JSON-RPC 2.0 message per line. Nothing else is written to stdout; logger
output and diagnostics go to stderr.

Supported surface:

- `initialize` (protocol version negotiation, agent info,
  `authMethods: []`, capability advertisement) and repeated
  `initialize`; advertises `loadSession`, image/audio/embedded-context
  prompts, MCP Streamable HTTP, `auth.status`, and session capabilities
  for list, delete, resume, close, title, options, `systemPrompt`
  (append/override), and `additionalDirectories`
- `session/new` with an absolute `cwd` and `mcpServers`: stdio servers
  are launched as subprocesses and HTTP servers use Streamable HTTP;
  their tools are exposed as `mcp__<server>__<tool>`. MCP credentials
  and env values are never logged or persisted. Unavailable servers
  produce a `notice` when the client advertises `session.notices`
- `session/new` also accepts `additionalDirectories`, `systemPrompt`,
  and initial `configOptions`; returns `sessionId`, `modes`, and
  `configOptions` (including the boolean `auto_approve` option when the
  client advertises boolean config options)
- `session/load` (`loadSession: true`): restores a persisted transcript,
  replays the full conversation history with user/agent message chunks
  (including image/audio content and `messageId`s), thought chunks, and
  tool-call updates before responding with the initial mode/option
  state, and continues the same conversation on later prompts; unknown
  sessions return `-32002` with `data.sessionId`
- `session/resume` (no history replay), `session/close` (idempotent,
  cancels active work), `session/list` (cwd filter, cursor pagination,
  persisted titles/timestamps), `session/delete`, `session/set_title`
  (normalized titles), `session/options`, `session/set_mode`, and
  `session/set_config_option` for the `mode` and `auto_approve` options
- modes `ask` (request permission before writes/commands), `code`
  (auto-approve writes/commands), and `readonly` (deny writes/commands)
- `session/prompt` with `text`, `resource_link`, embedded `resource`
  (text/blob), `image`, and `audio` content blocks, run asynchronously
  so cancellation and multiple sessions work concurrently
- `session/update` streaming of `agent_message_chunk` and
  `agent_thought_chunk` (with `messageId`), `usage_update`,
  `tool_call`/`tool_call_update` (`pending` → `in_progress` →
  `completed`/`failed`, with diff, terminal, and session references),
  `plan`/`plan_update`/`plan_removed`, `available_commands_update`,
  `current_mode_update`, `config_option_update`, `session_info_update`,
  `compaction_update`/`compaction_summary_chunk`, `notice`, and
  `subagent_update`/`session_message`/`session_message_chunk`
- slash commands advertised via `available_commands_update`: `/help`,
  `/status`, and `/compact` (when the client supports compaction);
  `/compact` summarizes the transcript through the model, replaces the
  context with the summary, and reports compaction updates/status
- `session/cancel` prompt cancellation (returns `cancelled`), plus
  `$/cancel_request` and timeouts for outgoing client requests
- `session/request_permission` before `write_file` and `bash` in `ask`
  mode (`allow_once` / `reject_once`; only an explicit `allow_once`
  approves)
- `fs/read_text_file` and `fs/write_text_file` when the client
  advertises those capabilities, falling back to local file IO otherwise;
  writes report diff content using the old/new text
- `bash` runs in the client terminal (`terminal/create`,
  `terminal/wait_for_exit`, `terminal/output`, `terminal/kill`,
  `terminal/release`) when the client advertises `terminal`, falling
  back to local `sh -c` otherwise
- `auth/status` reports credential state (`authenticated` or
  `unauthenticated`) without exposing secrets; the `acp` library also
  supports handler callbacks for `authenticate`, `logout`,
  `auth/status_update`, and `-32000` authentication-required errors
- elicitation: `ask_user` exposes form-mode `elicitation/create` when
  the client advertises form support; `acp` also exposes URL-mode
  parameters and `elicitation/complete`
- tools `update_plan` (identified plans when advertised, legacy `plan`
  otherwise), `ask_user`, and `delegate_task`; subagents are exposed as
  announced child sessions with read-only tools, streamed child updates,
  session-directed messages, session references, and parent/child work
  state
- extension hooks for custom `_…` / `$/…` methods and notifications,
  `_meta` passthrough for capabilities/session setup/tool calls
- stop reasons `end_turn`, `max_tokens`, `max_turn_requests`, and
  `cancelled`; provider errors become JSON-RPC errors

The reusable ACP server library lives in `acp`: `acp_protocol` owns pure
framing, validation, and conversion helpers; `acp_updates` owns session
update/notification constructors; `acp_handler` defines the callback
behaviour; `acp_conn` owns the connection, pending client requests,
session/child-session tables, and capability-gated update delivery; and
`acp` provides the stdio runner and public API consumed by agents such as
baymax. The baymax-specific layer supplies `baymax_acp_handler` (agent
identity, session callbacks, persistence, and load replay),
`baymax_acp_session` (one `pi_agent` per session, commands, compaction,
and event translation), `baymax_acp_format` (transcript and tool
metadata conversion), `baymax_acp_tools` (builtin tools bridged to client
filesystem, terminal, and elicitation calls), `baymax_mcp` (stdio and
HTTP MCP clients), `baymax_subagent` (child sessions), `baymax_ask_user`,
and `baymax_plan_tool`. `baymax_session_store` persists transcripts as
JSON under `$XDG_STATE_HOME/baymax/sessions` (default
`~/.local/state/baymax/sessions`, override with `BAYMAX_SESSION_DIR`).
Transcripts are written atomically after each completed prompt and on
session shutdown; the system prompt is rebuilt on load rather than
stored.

## qwen

The `qwen` app drives Qwen3-Embedding-0.6B and Qwen3-Reranker-0.6B
locally: the Erlang side owns the Hugging Face Hub cache, tokenizer
fixtures, and tensor parsing, while the forward pass runs in an external
helper (MLX/ONNX) reached over a port.

```erlang
Repo = <<"Qwen/Qwen3-Embedding-0.6B">>,
M = qwen_model:load(Repo, [{dir, <<"/path/to/snapshot">>}]),
Vec = qwen_model:embed(M, <<"What is the capital of France?">>,
                       [{instruct, <<"Given a web search query, retrieve relevant passages that answer the query">>}]),
%% => 1024 floats, L2-normalized (last-token pooling)

R = qwen_model:load(<<"Qwen/Qwen3-Reranker-0.6B">>, []),
Score = qwen_model:rerank(R, Query, Document),
%% => 0.99984 (P(relevant), sigmoid of yes/no logits)
qwen_model:rerank_batch(R, Query, Documents).
```

- **`qwen_hub`** speaks the standard `huggingface_hub` cache layout
  (`HF_HUB_CACHE`/`HF_HOME`/`XDG_CACHE_HOME`, `refs`/`blobs`/`snapshots`,
  sha256-addressed blobs, symlinked snapshots), so a cache warmed by any
  other HF stack is reused as-is; `ensure/2` downloads only missing
  files, `ensure_bang/2` raises.
- **`qwen_tokenizer`** is a byte-level BPE implementation: NFC
  normalization, the GPT-2-style pretokenizer, ranked merges, and
  added-token splitting. It passes the 45-case reference suite in
  `apps/qwen/test/tokenizer_reference.json` (skipped when the snapshot
  is not cached).
- **`qwen_safetensors`** parses the header and loads raw tensor binaries.
- **`qwen_port`** speaks length-prefixed JSON (`{packet, 4}`) to the
  executable named by `QWEN_INFERENCE_HELPER`; without it,
  `available/0` is `false`.
- **`qwen_model`** composes them: `embed/2,3` and `embed_batch/2`
  (last-token pool + L2 norm, `Instruct: ...\nQuery:` prefixing) and
  `rerank/3`/`rerank_batch/3` (official reranker prompt, sigmoid over
  the `yes`/`no` logits, using the official Qwen3-Reranker suffix).

## The mental model

The port keeps pi's two most important boundaries:

```
[Agent message] ──transform_context──▶ [Agent message]
                ──convert_to_llm─────▶ LLM messages ──stream_fn──▶ provider
```

1. **`pi_message` maps** are the transcript type. Custom app messages go
   through the `#{type => custom, kind, payload, timestamp}` escape hatch
   (`pi_message:custom/2,3`).
2. **`stream_fn`** is the only provider-facing interface
   (`fun(Model, Context, Options, Emit) -> Message`). It must never raise:
   failures are returned as an assistant message with
   `stop_reason => error | aborted`.
3. **The loop** (`pi_loop:run/6`, run in a supervised process spawned by
   the Agent) owns turn scheduling, tool execution, and event emission.
4. **`pi_agent`** is a GenServer owning the messages, listeners, and the
   steering/follow-up queues; `prompt/2`/`continue/1` are async and
   `prompt_sync/2`/`continue_sync/1` block until the run finishes.

## A minimal agent

```erlang
start_agent() ->
    Model = pi_model:new([
        {model_id, <<"gpt-4.1-mini">>},
        {model_name, <<"GPT-4.1 mini">>},
        {provider, <<"openai">>},
        {api, <<"openai">>},
        {base_url, <<"https://api.openai.com/v1">>},
        {context_window, 128000},
        {max_tokens, 16384}
    ]),
    {ok, Agent} = pi_agent:start_link([
        {system_prompt, <<"You are a concise coding agent.">>},
        {model, Model},
        {tools, pi_builtin_tools:create()},
        {stream_fn, pi_openai:create()}
    ]),
    _Unsubscribe = pi_agent:subscribe(Agent, fun
        ({message_update, _Msg, {text_delta, _Idx, Delta, _Partial}}) ->
            io:put_chars(Delta);
        ({tool_execution_start, _Id, Name, Args}) ->
            io:format("\n[tool] ~s ~p~n", [Name, Args]);
        ({message_end, #{type := assistant}}) ->
            io:put_chars("\n");
        (_Event) ->
            ok
    end),
    pi_agent:prompt(Agent, <<"List the files in this directory.">>),
    %% or, blocking until the run finishes:
    %% pi_agent:prompt_sync(Agent, <<"List the files in this directory.">>)
    Agent.
```

Prompting again while a run is still in flight raises
(`pi_agent:streaming/1` reports the in-flight state).

`pi_openai:create/1` defaults `api_key:` to `OPENAI_API_KEY`. The
`Agent` can also supply a key per run via `api_key` or `get_api_key`;
the provider prefers the per-run value when present. The baymax app
resolves `API_KEY` / `BASE_URL` / `MODEL` from the environment with a
`.env` fallback (`pi_dotenv`).

## Defining a tool

A tool is a JSON Schema plus a function:

```erlang
word_count_tool() ->
    pi_tool:build(
        <<"word_count">>,
        <<"Count the words in a UTF-8 file.">>,
        pi_schema:obj(
            [{<<"path">>, pi_schema:str([{description, <<"File path">>}])}],
            [{required, [<<"path">>]}]),
        fun(Context) ->
            Args = maps:get(args, Context),
            Path = pi_tool_helpers:string_arg(Args, <<"path">>),
            {ok, Content} = file:read_file(Path),
            Words = length([
                W
             || W <- binary:split(Content, <<" ">>, [global]), W =/= <<>>
            ]),
            pi_tool:text(
                integer_to_binary(Words), [{details, #{words => Words}}]
            )
        end
    ).
```

Tools can:

- return `pi_tool:text/1,2` or build the result map directly with
  `pi_tool:result/5`;
- set `is_error => true` without raising;
- set `terminate => true` to stop the loop when **every** result in the
  batch does;
- raise on failure — the loop converts the exception into an error tool
  result (prefer staying inside the tool-result protocol).

Argument validation (`pi_json_schema:validate_arguments/2`) happens
before `execute`. The bundled validator supports `type`, `required`,
`properties`, `additionalProperties`, `items`, `enum`, `const`, numeric
bounds, string lengths, `allOf`, and `anyOf`. It is intentionally small;
swap in a full JSON Schema library if you need one.

## Event flow

A text-only prompt:

```
agent_start
turn_start
{message_start, User}
{message_end, User}
{message_start, Assistant}
{message_update, Assistant, {text_delta, ...}}
{message_end, Assistant}
{turn_end, Assistant, ToolResults}
{agent_end, Messages}
```

A tool-using prompt:

```
...
{message_end, Assistant}                     % contains tool calls
{tool_execution_start, Id, Name, Args}
{tool_execution_end, Id, Name, Result, IsError, DurationMs}
{message_start, ToolResult}
{message_end, ToolResult}
turn_start                                   % next turn
{message_start, Assistant}
...
{turn_end, Assistant, ToolResults}
{agent_end, Messages}
```

Notes:

- `message_update` is emitted only for assistant messages.
- `agent_end` is the last event; listeners are functions (called
  synchronously) or pids (sent `{agent_event, Event}`).
- `pi_agent:subscribe/2` returns an unsubscribe function.
- `pi_agent:streaming/1` and friends are updated before listeners run.

## Hooks

```erlang
{ok, Agent} = pi_agent:start_link([
    {model, Model},
    {stream_fn, StreamFn},
    {before_tool_call, fun(Context, _Signal) ->
        case maps:get(name, maps:get(call, Context)) of
            <<"bash">> -> #{block => true, block_reason => <<"bash is disabled">>};
            _ -> nil
        end
    end},
    {finish_turn, fun(_Turn, _Signal) -> 'end' end}
]).
```

`after_tool_call` can amend a result (`#{content => ..., details => ...}`).
`finish_turn` mirrors pi's decisions: `'end'` (quoted, it is a keyword)
stops after `turn_end`, `continue` forces one more provider request, and
`nil` is normal scheduling.

The low-level loop also accepts `transform_context` (prune/compact/inject
before conversion) and `convert_to_llm` (drop non-LLM custom messages).

## Steering and follow-up queues

```erlang
pi_agent:steer(Agent, pi_message:user(<<"Stop and do this instead.">>)),
pi_agent:follow_up(Agent, pi_message:user(<<"After you finish, write a summary.">>)),
pi_agent:prompt(Agent, <<"Start the task.">>),

pi_agent:clear_steering_queue(Agent),
pi_agent:clear_follow_up_queue(Agent),
pi_agent:clear_all_queues(Agent).
```

Queue modes are the atoms `one_at_a_time` (default) and `all`:
`one_at_a_time` injects one queued message per drain point; `all` injects
every queued message at once. Set them with `steering_mode` /
`follow_up_mode` at start, or later with `set_steering_mode/2` /
`set_follow_up_mode/2`.

Steering is polled after a turn's tool results. Follow-up is polled only
when the agent would otherwise stop. This is the same two-queue design as
pi.

## Adding a provider

A provider is just a function. The Anthropic Messages API, for example,
can be implemented by translating the transcript, sending an SSE request,
and emitting the same events:

```erlang
MyProvider = fun(Model, Context, Options, Emit) ->
    %% 1. convert Context messages to the provider wire format
    %% 2. stream the response
    %% 3. Emit({assistant_start, ...}) / {text_start, ...} / {text_delta, ...}
    %% 4. return the final assistant message
    %% Never raise: encode failures as stop_reason => error | aborted.
    Message
end.
```

The OpenAI provider in `apps/agent_llm/src/pi_openai.erl` is a complete
reference (SSE parsing, tool-call accumulation, usage mapping). The agent
test suite contains a small scripted provider (`pi_scripted`) that shows
the smallest possible implementation.

## Design notes and differences from pi

These are deliberate scope choices, not accidents:

- **Tool declarations live on the request context** (`pi_llm_context`
  tools) rather than in system messages with add/remove patches.
- **Abort is cooperative.** `pi_signal` is a flag on `:atomics` checked
  by providers and tools; it is not a process kill. The loop still checks
  it between tool calls and stream chunks.
- **JSON Schema validation is a subset**, not a full implementation.
- **Costs are not computed.** Token usage is tracked; `cost_usd` is zero.
- **MCP stdio and Streamable HTTP are supported; SSE is not advertised**
  (deprecated transport). No codemode, proxy chains, or retries yet. The
  ACP server persists sessions for `session/load`.
- **`duration_ms` holds real milliseconds** (integer) everywhere it
  appears in events and tool results.

The agent loop runs in a process spawned (under `pi_core_sup`) by
`pi_agent:prompt/2`/`continue/1`; the `*_sync` variants block until the
run finishes. Parallel tool calls fork further processes. This keeps
event ordering easy to reason about: `tool_execution_end` follows
completion order, while persisted tool-result messages remain in
assistant source order, matching pi.

## Next steps

1. **Anthropic provider** — reuse `stream_fn`; map thinking blocks and tool
   use.
2. **Retries/backoff** — wrap `stream_fn`; keep the no-raise contract.
3. **More tools** — `edit_file`, `apply_patch`.
4. **Automatic compaction** — trigger compaction from token estimates via
   `transform_context`.

## License

MIT (same as pi).
