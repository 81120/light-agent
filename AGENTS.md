# AGENTS.md — project conventions for pi (baymax)

An Elixir port of the OCaml `pi` project (itself a port of
`@earendil-works/pi-agent-core`): agent runtime + TUI, and the `baymax`
app — a smart personal agent. Follow these rules in every change.

## Apps

Five Mix apps in this umbrella project, one directory each under `apps/`:

```
agent_core/   fundamental agent building: AgentCore.Message (transcript
              structs), AgentCore.Agent (GenServer + async loop),
              AgentCore.Loop, AgentCore.Model, AgentCore.Tool,
              AgentCore.Schema, AgentCore.JsonSchema, AgentCore.Signal,
              AgentCore.BuiltinTools (aggregating the one module per tool
              in builtin_tools/)
agent_llm/    connects LLMs to the agent: AgentLlm.OpenAI (stream_fn
              provider), AgentLlm.Dotenv; depends on agent_core
agent_tui/    the terminal UI: AgentTui.Component, AgentTui.Tui,
              AgentTui.Layout, AgentTui.Editor, AgentTui.Markdown, ...;
              depends on neither agent app
baymax/       the app: Baymax.Config (env/.env → provider), Baymax.Fmt
              (styling + formatting), Baymax.PaletteView, Baymax.Transcript
              (streaming view over agent events), Baymax.App (composition
              root + run loop), and Baymax.WebSearch (app-level tool);
              depends on agent_core, agent_llm, and agent_tui
qwen/         local Qwen3 embedding + reranking: Qwen.Hub (Hugging Face
              Hub cache: locate/ensure, standard models--ORG--NAME layout),
              Qwen.Safetensors, Qwen.Tokenizer (byte-level BPE, NFC,
              pretokenizer, merges), Qwen.Transformer (dense forward pass
              as Nx.Defn over Emily.Backend/MLX), Qwen.Model (embed /
              rerank); depends on emily, nx, jason, and req; no app deps
```

- Module namespaces are `AgentCore.*`, `AgentLlm.*`, `AgentTui.*`,
  `Baymax.*`, `Qwen.*`; alias them (`alias AgentCore.{Message, Agent}`) at
  the top of the using module.
- `agent_core`'s `Application` starts only `AgentCore.TaskSup`
  (supervising prompt runs and parallel tool tasks). There is no shared
  ETS state anywhere in the project: `AgentCore.Agent` is a GenServer
  owning its own state, and all TUI widget state lives inside the TUI
  GenServer.

## Commands

```sh
rebar3 compile         # compile the whole umbrella
rebar3 eunit           # all suites (agent + agent_tui + baymax + qwen)
rebar3 fmt -w          # erlfmt, print width 80; MUST be clean
rebar3 fmt --check     # verify formatting before finishing
rebar3 shell           # then: baymax_app:run()  (needs a TTY)
rebar3 escriptize      # build _build/default/bin/baymax
```

The project is a pure Erlang/OTP 29 rebar3 umbrella; there is no Mix or
Elixir. Tests are eunit modules under `apps/*/test/*.erl`.

Formatting uses `erlfmt` configured in `rebar.config` with print width
80. Never hand-format; run `rebar3 fmt -w`.

## Erlang project (rebar3)

The project is a native Erlang/OTP 29 umbrella built with rebar3.

- Modules live in `apps/<app>/src/*.erl`; tests in `apps/<app>/test/*.erl`.
- Module names are `pi_*` (agent_core/agent_llm/agent_tui), `baymax_*`
  (baymax), and `qwen_*` (qwen), e.g. `pi_agent`, `pi_loop`, `pi_openai`,
  `pi_schema`.
- Value types are plain maps: messages carry `type => system|user|assistant|
  tool_result|custom`; tools, models, usage, and LLM contexts are maps with
  atom keys (`pi_message`, `pi_tool`, `pi_model`, `pi_usage`,
  `pi_llm_context`).
- Runtime uses OTP standard libraries only: built-in `json` (OTP 27+),
  `inets`/`httpc` + `ssl`, `gen_server`/`supervisor`, `atomics`.
- `pi_core_sup` is a dynamic supervisor whose children are started with
  `pi_task:start_link/1`; `pi_core_app` is the `agent_core` application
  callback. The HTTP clients add OTP lib paths that may be missing from the
  code path (needed for `httpc`'s `http_util`) before issuing a request.
- `qwen` inference is delegated to an external helper process exposed via
  `QWEN_INFERENCE_HELPER` (length-prefixed JSON over a port); the Erlang side
  is `qwen_port`/`qwen_model`.
- Do not use `send/2` (not a BIF): use `erlang:send/2` or `!`. Erlang function
  names cannot contain `?`; use `aborted/1`, `streaming/1`, `partial_emitted/0`.

## Style: idiomatic Elixir

- Prefer the standard library plus `Enum`/`Stream`/`String`; external
  deps are only `jason` (JSON) and `req` (HTTP), declared in
  `agent_llm` and `baymax` — plus `nx`/`emily` in the `qwen` app.
- Pattern matching and the pipe operator over nested `case`/`if`.
- Errors:
  - Escaping / programmer errors: `raise ArgumentError, "..."`.
  - Tool failures: stay inside the tool-result protocol
    (`is_error: true` in the `ToolResultMessage`), never raise out of
    `execute`.
  - Providers (`stream_fn`): **must never raise**; encode failures as an
    assistant message with `stop_reason: :error` or `:aborted`.
- Do not write comments in code.
- Do not leave useless or dead code: when a change makes a function or
  clause obsolete, delete it in the same change. Exception:
  `agent_tui`'s ported public API surface (modules, functions, and
  setters kept for upstream pi-agent-core parity, e.g.
  `AgentTui.Theme` or test-only components) is deliberate, not dead
  code.
- Use `@spec` on public functions when it aids readability; put shared
  shapes in structs (`defstruct` with `@enforce_keys` for required
  fields), not bare maps.
- OCaml variants are tagged tuples (`{:text_delta, idx, delta, partial}`)
  and structs (`%AgentCore.Message.ToolCall{}`); keep field names
  identical to the OCaml ones (`tool_call_id`, `duration_ms`, ...) —
  except that `duration_ms` holds real milliseconds (integer), fixing
  the OCaml originals' quirk of storing seconds there.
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

- All I/O uses plain Elixir (`File.read!`, `File.write!`, `File.ls/1`)
  and `System.cmd/3` (see `AgentCore.BuiltinTools`); HTTP uses `req`
  with `into:`-fun streaming in `AgentLlm.OpenAI`.
- The agent loop runs in a process spawned (under `AgentCore.TaskSup`)
  by `AgentCore.Agent.prompt`/`continue`; the `*_sync` variants block
  until the run finishes. Fork processes only for parallel tool calls
  (`Task.Supervisor` / `Task.start`). Event ordering matters:
  `tool_execution_start` follows assistant source order, events from
  running tools follow completion order, while persisted tool results
  keep assistant source order.
- Abort is cooperative (`AgentCore.Signal` on `:atomics`, checked by
  providers/tools), not process kill.
- The TUI runs in its own linked GenServer owning all widget state;
  `request_render` sends a message to it and may be called from any
  process.
- Blocking sleep: `Process.sleep`; timers via `Process.send_after`.

## Architecture boundaries (keep them)

```
[Agent message] ──transform_context──▶ [Agent message]
                ──convert_to_llm─────▶ LLM messages ──stream_fn──▶ provider
```

- `AgentCore.Message` structs are the transcript type; custom app
  messages go through the `%AgentCore.Message.CustomMessage{kind,
  payload, timestamp}` escape hatch.
- `stream_fn` is the only provider-facing interface; adding a provider
  means writing one (see `AgentLlm.OpenAI`, and the `Scripted` provider
  in the agent tests for the minimal example).
- The loop (`AgentCore.Loop`) owns turn scheduling
  and tool execution; the agent owns mutable state, listeners, and the
  steering/follow-up queues. Don't leak loop internals into UI code;
  UIs subscribe and render agent events.
- Tools are `AgentCore.Tool` values: JSON Schema
  (`AgentCore.Schema`) + an `execute` function. Argument validation
  (`AgentCore.JsonSchema`) runs before `execute`.

## TUI rules (`agent_tui/`, the `baymax` app)

- Components are modules registered with `AgentTui.Tui.register(tui,
  module, opts)`, which returns a `%AgentTui.Component{id, module, tui}`
  handle; all component state lives in the TUI GenServer. They implement
  `init(opts)`, `render(state, width, env)`, and
  `handle_input(state, data, env)`. Mutate state with
  `Component.update/2` (a cast into the TUI journal) and follow with
  `Tui.request_render/1`; read it from outside with `Component.state/1`
  (raises if called from the TUI process) or from `Env.component_state/2`
  during render.
- Rendering model: components return styled strings and never position
  the cursor; the cursor line carries the cursor marker and
  `AgentTui.Tui` resolves it.
- Layout is the explicit tree in `AgentTui.Layout`: leaf / vstack /
  hstack / scroll with layout opts (`basis` / `grow` / `shrink` /
  `visible` as closures). Visibility is decided per frame by closures
  reading registered component state — never rebuild the tree per
  update.
- Sizing: components only know height. In hstack, children get width
  via `basis` (fixed) or `grow`/`shrink` weights; there is no intrinsic
  width.
- Inline TUI (`AgentTui.Tui`) paints into scrollback; the alt-screen
  variant (`AgentTui.TuiAltScreen`) paints a fixed viewport with row
  diffs. The baymax app uses the alt-screen stack exclusively.
- The alt-screen TUI renders **only on `request_render`**; anything
  that must tick (clocks, loaders) calls `request_render` from a
  process or event handler.
- ANSI styling in the baymax app goes through the `Baymax.Fmt` aliases
  (`accent`/`dim`/`green`/`red`/`yellow`); measure text with
  `AgentTui.Utils.visible_width`, wrap/slice with the
  `AgentTui.Utils` helpers — never `String.length` on styled strings.
  `AgentTui.Width` is the pure width table (East Asian
  wide/fullwidth + zero-width) replacing uucp; segmentation is
  `String.graphemes/1` replacing uuseg.
- `AgentTui.Keys.matches_key` / `AgentTui.Keybindings.matches` for
  input matching; new bindings belong in
  `AgentTui.Keybindings`, not ad-hoc byte compares.

## qwen rules (`apps/qwen/`)

- `defn` inputs must not contain bare lists (`Nx.LazyContainer` raises
  on `List`): the transformer struct keeps `layers` as a public list,
  but `hidden_states/2` converts it to an index-keyed map before
  entering the traced code.
- Trace-time loops live in `deftransformp` (plain Elixir at trace
  time); `Enum.reduce` and friends cannot run inside traced `defn`
  bodies. `:math` is not callable in `defn` — precompute derived
  scalars (attention `scale`) into `Cfg` (a `keep:` field, plain
  Elixir at trace time).
- `Nx.Container` derives require an explicit `containers:` list on
  Nx 1.x; tensors inside `keep:` fields are forbidden.
- Weights default to `Emily.Backend` (MLX); `Emily.Fast` kernels are
  `deftransform`s with pure-Nx fallbacks, so the same code runs on
  `Nx.BinaryBackend` (tests) and MLX (runtime). Mixed-backend ops are
  fine: Emily handles `Nx.BinaryBackend` args transparently.
- Hub cache conventions: honor `HF_HUB_CACHE`/`HF_HOME`/
  `XDG_CACHE_HOME`, standard `models--ORG--NAME` layout, sha256 blobs
  + symlinked snapshots. Tests never download: use `Hub.locate/2`
  (read-only) and skip silently when the snapshot is absent;
  `Hub.ensure!/2` is for runtime code only.
- The OCaml `model.ml` `reranker_suffix` constant is corrupted on
  disk; this port uses the official Qwen3-Reranker suffix
  (`<|im_start|>think\n\n<|im_start|>assistant\n\n` tail).

## Testing

- ExUnit suites live in `apps/agent_core/test`,
  `apps/agent_tui/test`, `apps/agent_llm/test`, `apps/baymax/test`,
  and `apps/qwen/test` (hub, safetensors, tokenizer + 45-case
  reference suite, transformer, model). 146 tests total, all ported
  from the OCaml suites.
- Agent tests use the `Scripted` provider (deterministic `stream_fn`) —
  never hit the network in tests.
- TUI tests use `AgentTui.VirtualTerminal` / component `render`
  against lists of strings; assert on rendered lines or
  `AgentTui.Utils.visible_width`, never on raw composited alt-screen
  output (it contains ANSI resets).
- qwen tests are hermetic (raw binary fixtures); the real-model
  integration tests run only when the Qwen snapshots are already in the
  HF cache (`qwen_hub:locate/2` guard, silent skip otherwise) and the
  external inference helper is configured; they never download.
- Every new layout node, component, or `Agent` feature needs a test in
  the matching suite; run `rebar3 eunit` before finishing.
- When updating code, keep everything around it consistent in the same
  change: verify the affected behavior still works (`rebar3 compile` /
  `rebar3 eunit`), fix anything the change broke, and update the related
  documentation (README, help text) so it never describes stale
  behavior.

## Things that are deliberately out of scope

No MCP, no session persistence, no retries/backoff, no Anthropic
provider, no context compaction yet (see README "Next steps"). The
`duckdb_native` package from the OCaml tree was deliberately not
ported (`mlx_native` became the `qwen` app). If a task touches one of
those, confirm scope before building it.
