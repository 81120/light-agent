# AGENTS.md — project conventions for pi (baymax)

A native Erlang/OTP port of
`@earendil-works/pi-agent-core`: agent runtime and an ACP server, and the
`baymax` app — a smart personal agent for ACP clients. Follow these rules
in every change.

## Apps

Five rebar3 apps in this umbrella project, one directory each under
`apps/`, modules in `apps/<app>/src/*.erl`:

```
acp/          standalone Agent Client Protocol server library: acp
              (stdio runner + public API), acp_conn (JSON-RPC
              connection, sessions, child sessions, client requests),
              acp_handler (agent callback behaviour), acp_protocol (pure
              validation + conversion helpers), acp_updates (session
              update and notification constructors); no app deps
agent_core/   fundamental agent building: pi_message (transcript maps),
              pi_agent (GenServer + async loop), pi_loop, pi_model,
              pi_tool, pi_schema, pi_json_schema, pi_signal,
              pi_builtin_tools (aggregating the one module per tool:
              pi_read_file, pi_write_file, pi_list_files,
              pi_search_code, pi_bash)
agent_llm/    connects LLMs to the agent: pi_openai (stream_fn provider),
              pi_openai_stream, pi_sse, pi_dotenv; depends on agent_core
baymax/       baymax ACP agent: baymax_config (env/.env → provider),
              baymax_tools (shared prompt/tool assembly),
              baymax_web_search (app-level tool), baymax_acp_handler
              (acp_handler callbacks + persistence + load replay),
              baymax_acp_session (one pi_agent per session + event
              bridge), baymax_acp_format (transcript/tool → ACP
              updates), baymax_acp_tools (client fs/terminal/permission
              tool bridge), baymax_mcp (MCP stdio + Streamable HTTP
              clients), baymax_subagent (child subagent sessions),
              baymax_ask_user (elicitation tool), baymax_plan_tool (plan
              updates), baymax_session_store (persisted ACP session JSON
              store), baymax (escript entry: ACP default, `--acp`/`acp`
              aliases); depends on agent_core, agent_llm, and acp
qwen/         local Qwen3 embedding + reranking: qwen_hub (Hugging Face
              Hub cache: locate/ensure, standard models--ORG--NAME
              layout), qwen_safetensors, qwen_tokenizer (byte-level BPE,
              NFC, pretokenizer, merges), qwen_model (embed/rerank) and
              qwen_port (length-prefixed JSON to the external inference
              helper); no app deps
```

- Module prefixes are `pi_*` (agent_core/agent_llm), `acp_*` (acp),
  `baymax_*` (baymax), and `qwen_*` (qwen), e.g. `pi_agent`, `pi_loop`,
  `pi_openai`, `pi_schema`, `acp_protocol`.
- `agent_core`'s application starts only `pi_core_sup`, a dynamic
  supervisor for prompt runs and parallel tool tasks
  (`pi_task:start_link/1`). There is no shared ETS state anywhere in the
  project: `pi_agent` is a GenServer owning its own state, and ACP
  connection/session state lives in `acp_conn`/`baymax_acp_session`.

## Commands

```sh
rebar3 compile         # compile the whole umbrella
rebar3 eunit           # all suites (agent + acp + baymax + qwen)
rebar3 fmt -w          # erlfmt, print width 80; MUST be clean
rebar3 fmt --check     # verify formatting before finishing
rebar3 lint            # Elvis: naming, complexity, structure, best practices
elp eqwalize-all --no-connect  # eqWAlizer (needs JRE/JDK on PATH or JAVA_HOME)
rebar3 shell           # then: baymax:main([])  (ACP over stdio)
rebar3 escriptize      # build _build/default/bin/baymax (ACP over stdio)
```

The project is a pure Erlang/OTP 29 rebar3 umbrella. Tests are eunit
modules under `apps/*/test/*.erl`. Formatting is owned exclusively by
`erlfmt` configured in `rebar.config` with print width 80 — never
hand-format. Elvis does not duplicate formatting rules; it focuses on
naming, complexity, code structure, and best practices.

## Erlang project (rebar3)

- Value types are plain maps: messages carry `type =>
  system|user|assistant|tool_result|custom`; tools, models, usage, and
  LLM contexts are maps with atom keys (`pi_message`, `pi_tool`,
  `pi_model`, `pi_usage`, `pi_llm_context`).
- Runtime uses OTP standard libraries only: built-in `json` (OTP 27+),
  `inets`/`httpc` + `ssl`, `gen_server`/`supervisor`, `atomics`.
- The HTTP client adds OTP lib paths that may be missing from the code
  path (needed for `httpc`'s `http_util`) before issuing a request;
  `pi_openai:ensure_otp_paths/0` is the hook for that.
- `qwen` inference is delegated to an external helper process exposed via
  `QWEN_INFERENCE_HELPER` (length-prefixed JSON over a port); the Erlang
  side is `qwen_port`/`qwen_model`.
- Do not use `send/2` (not a BIF): use `erlang:send/2` or `!`. Erlang
  function names cannot contain `?`; use `aborted/1`, `streaming/1`,
  `partial_emitted/0`.

### Records: keep state records classic

`-record #state{...}` is OTP 29's *native record* syntax. It works only
inside the defining module. **Never** use it for a state record that
another module reads or updates:

- `-import_record(Mod, [state])` does not give the importer the native
  representation, so the first `S#state{...}` update fails at runtime
  with `badrecord`.
- Cross-module state belongs in a classic record in an include file, or
  in a plain map.

Records that never leave their module (`pi_agent`) may stay native, but
prefer classic records for consistency when editing them.

## Style

- Prefer standard library modules (`lists`, `maps`, `binary`, `string`,
  `unicode`, `json`); pattern matching and small clauses over nested
  `case`/`if`.
- Errors:
  - Escaping / programmer errors: `erlang:error({reason, ...})`.
  - Tool failures: stay inside the tool-result protocol
    (`is_error => true` in the `pi_tool:result/5` map), never raise out
    of `execute`.
  - Providers (`stream_fn`): **must never raise**; encode failures as an
    assistant message with `stop_reason => error | aborted`.
- Do not write comments in code.
- Do not leave useless or dead code: when a change makes a function or
  clause obsolete, delete it in the same change.
- Use `-spec` on exported functions when it aids readability; put shared
  shapes in `-type`/`-export_type` alongside the module. `warnings_as_errors`
  is on: unused variables/imports/functions fail the build — prefix
  deliberate unused bindings with `_`.
- Agent events are tagged tuples (`{text_delta, Idx, Delta, Partial}`)
  and messages are maps; keep field names stable across the project
  (`tool_call_id`, `duration_ms`, ...) — `duration_ms` always holds real
  milliseconds (integer).
- Use the latest language features to simplify the code: target the
  installed Erlang/OTP 29 (maps, `lists`/`string`/`unicode` APIs, the
  built-in `json` module, `atomics`, `gen_server`) instead of writing
  compatibility shims or older idioms.
- Keep the build-tool plugins (`erlfmt`, `rebar3_lint`) on current
  versions in `rebar.config`; the runtime has no third-party deps.

## Verification gate

- Every change must leave all checks green: after each update run
  `rebar3 compile` (`warnings_as_errors`), `rebar3 fmt --check`, and
  `rebar3 eunit` — never leave a red build behind; fix failures in the
  same change.

## Concurrency and IO: BEAM

- All I/O uses plain Erlang (`file:read_file/1`, `file:write_file/2`,
  `file:list_dir/1`, `os:cmd/1`, `open_port`); HTTP uses `httpc` with
  streaming (`stream`/`sync` options) in `pi_openai`.
- The agent loop runs in a process spawned (under `pi_core_sup`) by
  `pi_agent:prompt/2`/`continue/1`; the `*_sync` variants block until the
  run finishes. Fork processes only for parallel tool calls
  (`pi_core_sup:start_task/1` / `spawn`). Event ordering matters:
  `tool_execution_start` follows assistant source order, events from
  running tools follow completion order, while persisted tool results
  keep assistant source order.
- Abort is cooperative (`pi_signal` on `:atomics`, checked by
  providers/tools), not process kill.
- Blocking sleep: `timer:sleep/1`; timers via `erlang:send_after/3`.

## Architecture boundaries (keep them)

```
[Agent message] ──transform_context──▶ [Agent message]
                ──convert_to_llm─────▶ LLM messages ──stream_fn──▶ provider
```

- `pi_message` maps are the transcript type; custom app messages go
  through the `#{type => custom, kind, payload, timestamp}` escape hatch
  (`pi_message:custom/2,3`).
- `stream_fn` is the only provider-facing interface —
  `fun(Model, Context, Options, Emit) -> Message`; adding a provider
  means writing one (see `pi_openai`, and `pi_scripted` in the agent
  tests for the minimal example).
- The loop (`pi_loop:run/6`) owns turn scheduling and tool execution; the
  agent owns mutable state, listeners, and the steering/follow-up
  queues. Don't leak loop internals into the ACP layer;
  `baymax_acp_session` subscribes to agent events and translates them
  into `session/update` notifications through `acp`.
- Tools are `pi_tool:build/4,5` maps: JSON Schema (`pi_schema`) + an
  `execute` function. Argument validation
  (`pi_json_schema:validate_arguments/2`) runs before `execute`.

## ACP rules (`apps/acp/`, `apps/baymax/`)

- `acp` is a standalone ACP server library with no dependency on
  `agent_core`, `agent_llm`, or `baymax`; keep baymax identity, model,
  tools, transcript semantics, and persistence out of it. Agents consume
  it through its public API (`acp:run/1`, `start_link/1`, `handle_line/2`,
  `call_client/5`, `session_update/3`, `session_update_sync/3`,
  `prompt_done/4`, `register_child/3`, `auth_status_update/2`,
  `elicitation_complete/2`, `elicit/4,5`) and an `acp_handler`
  implementation.
- Keep protocol conversion and validation pure in `acp_protocol`,
  connection state/session table/client requests in `acp_conn`, callback
  behaviour and dispatch in `acp_handler`, and the stdio runner in `acp`.
  In baymax, keep transcript/tool metadata formatting in
  `baymax_acp_format`, one `pi_agent` per session in
  `baymax_acp_session`, client fs/terminal/permission tool bridging in
  `baymax_acp_tools`, MCP stdio/HTTP server clients in `baymax_mcp`,
  subagent child sessions in `baymax_subagent`, elicitation and plan
  tools in `baymax_ask_user`/`baymax_plan_tool`, identity/session
  callbacks and load replay in `baymax_acp_handler`, and persisted JSON
  transcripts in `baymax_session_store`. The `acp` library must stay
  agent-agnostic: `_meta` passthrough, extension method hooks, update
  capability gating (notices/compaction/plan/subagents), and child
  session restrictions belong in `acp_protocol`/`acp_conn`/`acp_updates`;
  baymax owns MCP, tools, auth status, and session behavior. MCP env and
  headers are credentials: never log or persist them.
- `baymax`, `baymax --acp`, and `baymax acp` speak newline-delimited
  JSON-RPC 2.0 over stdin/stdout. stdout carries protocol lines only;
  logs and diagnostics go to stderr. Advertise only capabilities that are
  actually implemented. There is no built-in terminal UI; clients provide
  the interface over ACP.
- The session `cwd` is the authoritative base path for tools. Client
  permission and fs calls must be gated by advertised client
  capabilities; use the local fallback otherwise.
- ACP sessions are persisted under `$XDG_STATE_HOME/baymax/sessions`
  (`BAYMAX_SESSION_DIR` overrides it); session IDs must pass
  `baymax_session_store` validation. `session/load` must replay history
  with `session/update` notifications before returning `{}` and continue
  from the restored transcript. Tests inject a temporary store dir and
  never write to the user's state directory.

## qwen rules (`apps/qwen/`)

- The forward pass is **not** in Erlang: `qwen_model` sends
  length-prefixed JSON (`{packet, 4}`) to the executable in
  `QWEN_INFERENCE_HELPER` through `qwen_port:call/1`. Keep the request
  protocol (`op` = `embed` / `embed_batch` / `rerank` / `rerank_batch`)
  aligned with the helper.
- Hub cache conventions: honor `HF_HUB_CACHE`/`HF_HOME`/
  `XDG_CACHE_HOME`, standard `models--ORG--NAME` layout, sha256 blobs
  + symlinked snapshots. Tests never download: use `qwen_hub:locate/2`
  (read-only) and skip silently when the snapshot is absent;
  `qwen_hub:ensure/2`/`ensure_bang/2` are for runtime code only.
- Use the official Qwen3-Reranker suffix
  (`<|im_start|>think\n\n<|im_start|>assistant\n\n` tail) in
  `qwen_model`; do not change it.
- Tokenizer changes must keep the 45-case reference suite
  (`apps/qwen/test/tokenizer_reference.json`) passing when the snapshot
  is cached.

## Testing

- eunit suites live in `apps/agent_core/test`, `apps/agent_llm/test`,
  `apps/acp/test`, `apps/baymax/test`, and `apps/qwen/test` (hub,
  safetensors, tokenizer + 45-case reference suite, model). 123 tests
  total.
- Agent tests use the `pi_scripted` provider (deterministic `stream_fn`)
  — never hit the network in tests. ACP library tests use a fake handler
  and line writer; baymax ACP tests add a scripted provider and temporary
  session store dir. Tests never use real stdio, a real provider, or the
  user's state directory.
- qwen tests are hermetic (raw binary fixtures); the real-model
  integration tests run only when the Qwen snapshots are already in the
  HF cache (`qwen_hub:locate/2` guard, silent skip otherwise) and the
  external inference helper is configured; they never download.
- Every new ACP/session/agent-core feature needs a test in the matching
  suite; run `rebar3 eunit` before finishing.
- When updating code, keep everything around it consistent in the same
  change: verify the affected behavior still works (`rebar3 compile` /
  `rebar3 eunit`), fix anything the change broke, and update the related
  documentation (README, help text) so it never describes stale
  behavior.

## Things that are deliberately out of scope

No local terminal UI (integrate through ACP clients), no MCP SSE
transport (deprecated; stdio and Streamable HTTP are supported), no
retries/backoff, no Anthropic provider, no automatic context compaction
trigger (manual `/compact` is supported; see README "Next steps"). A
native in-BEAM model implementation was deliberately avoided (`qwen`
uses the external inference helper instead). If a task touches one of
those, confirm scope before building it.
