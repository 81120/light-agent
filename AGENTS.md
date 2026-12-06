# AGENTS.md — project conventions for pi (baymax)

An Elixir port of the OCaml `pi` project (itself a port of
`@earendil-works/pi-agent-core`): agent runtime + TUI, and the `baymax`
app — a smart personal agent. Follow these rules in every change.

## Apps

Four Mix apps in this umbrella project, one directory each under `apps/`:

```
agent_core/   fundamental agent building: AgentCore.Types, AgentCore.Agent
              (loop + state), AgentCore.Schema, AgentCore.JsonSchema,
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
```

- Module namespaces are `AgentCore.*`, `AgentLlm.*`, `AgentTui.*`,
  `Baymax.*`; alias them (`alias AgentCore.{Types, Agent}`) at the top of
  the using module.
- `agent_core` and `agent_tui` own supervised `Store` GenServers (named
  ETS tables `:agent_core_state` / `:agent_tui_state`) started by their
  `Application` modules; `AgentCore.Ref` / `AgentTui.Ref` replicate
  OCaml `'a ref` on top of those tables.

## Commands

```sh
mix compile            # compile the whole umbrella
mix test               # all suites (agent + agent_tui + baymax)
mix format             # MUST be clean before finishing
mix baymax             # the app (needs a TTY)
```

During work on a single app, compile and test from that app's directory
(`cd apps/agent_core && mix test`) to avoid `_build` races with sibling
work; from the umbrella root, `mix` recurses into all apps.

`mix format` uses the root `.formatter.exs` (and the per-app
`apps/*/.formatter.exs`), all configured with `line_length: 80` — the
max length of each line is 80. Never hand-format; run `mix format`.

## Style: idiomatic Elixir

- Prefer the standard library plus `Enum`/`Stream`/`String`; external
  deps are only `jason` (JSON) and `req` (HTTP), declared in
  `agent_llm` and `baymax`.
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
  `AgentTui.Style` or test-only components) is deliberate, not dead
  code.
- Use `@spec` on public functions when it aids readability; put shared
  shapes in structs (`defstruct` with `@enforce_keys` for required
  fields), not bare maps.
- OCaml variants are tagged tuples (`{:text_delta, idx, delta, partial}`)
  and structs (`%AgentCore.ToolCall{}`); keep field names identical to
  the OCaml ones (`tool_call_id`, `duration_ms`, ...) — including the
  historical quirk that `duration_ms` holds seconds (float).
- Use the latest language features to simplify the code: target the
  installed Elixir/OTP (`~> 1.15` is the floor, but prefer what the
  toolchain supports — e.g. `dot`-format structs, `is_struct/2`,
  `then/2`, `String` grapheme/slice APIs) instead of writing
  compatibility shims or older idioms.
- Use the latest version of dependencies: keep `jason`, `req` (and any
  future dep) on their newest stable majors; when touching a `mix.exs`,
  run `mix deps.update <dep>` / `mix deps.update --all` and fix any
  deprecations rather than pinning old versions.

## Verification gate

- Every change must leave all checks green: after each update run
  `mix compile --warnings-as-errors`, `mix format --check-formatted`,
  and `mix test` (per-app while iterating, umbrella-wide before
  finishing) — never leave a red build behind; fix failures in the same
  change.

## Concurrency and IO: BEAM

- All I/O uses plain Elixir (`File.read!`, `File.write!`, `File.ls/1`)
  and `System.cmd/3` (see `AgentCore.BuiltinTools`); HTTP uses `req`
  with `into:`-fun streaming in `AgentLlm.OpenAI`.
- The agent loop (`AgentCore.Agent.prompt`) is synchronous inside the
  caller's process; fork processes only for parallel tool calls
  (`Task.Supervisor` / `Task.start`). Event ordering matters:
  `tool_execution_start` follows assistant source order, events from
  running tools follow completion order, while persisted tool results
  keep assistant source order.
- Abort is cooperative (`AgentCore.Signal` on `:atomics`, checked by
  providers/tools), not process kill.
- The TUI loop runs in its own linked process owning the render state;
  `request_render` may be called from any process (ETS flag).
- Blocking sleep: `Process.sleep`; timers via `Process.send_after`.

## Architecture boundaries (keep them)

```
[Agent message] ──transform_context──▶ [Agent message]
                ──convert_to_llm─────▶ LLM messages ──stream_fn──▶ provider
```

- `AgentCore.Types` message structs are the transcript type; custom app
  messages go through the `%AgentCore.CustomMessage{kind, payload,
  timestamp}` escape hatch.
- `stream_fn` is the only provider-facing interface; adding a provider
  means writing one (see `AgentLlm.OpenAI`, and the `Scripted` provider
  in the agent tests for the minimal example).
- The loop (`AgentCore.Agent` `run_agent_loop*`) owns turn scheduling
  and tool execution; the agent owns mutable state, listeners, and the
  steering/follow-up queues. Don't leak loop internals into UI code;
  UIs subscribe and render agent events.
- Tools are `AgentCore.Types.Tool` values: JSON Schema
  (`AgentCore.Schema`) + an `execute` function. Argument validation
  (`AgentCore.JsonSchema`) runs before `execute`.

## TUI rules (`agent_tui/`, the `baymax` app)

- Components are modules dispatched through `%AgentTui.Component{ref,
  module}` handles (state lives in ETS); they implement
- `render(width) :: [String.t()]`. `render` may return a cached list —
  callers treat it as read-only; drop caches on invalidate.
- Rendering model: components return styled strings and never position
  the cursor; the cursor line carries the cursor marker and
  `AgentTui.Tui` resolves it.
- Layout is the explicit tree in `AgentTui.Layout`: leaf / vstack /
  hstack / scroll with layout opts (`basis` / `grow` / `shrink` /
  `visible` as closures). Visibility is decided per frame by closures
  over ref state — never rebuild the tree per update.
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

## Testing

- ExUnit suites live in `apps/agent_core/test`,
  `apps/agent_tui/test`, and `apps/baymax/test` (config, formatting,
  palette). 108 tests total, all ported from the OCaml suites.
- Agent tests use the `Scripted` provider (deterministic `stream_fn`) —
  never hit the network in tests.
- TUI tests use `AgentTui.VirtualTerminal` / component `render`
  against lists of strings; assert on rendered lines or
  `AgentTui.Utils.visible_width`, never on raw composited alt-screen
  output (it contains ANSI resets).
- Every new layout node, component, or `Agent` feature needs a test in
  the matching suite; run `mix test` before finishing.
- When updating code, keep everything around it consistent in the same
  change: verify the affected behavior still works (`mix compile` /
  `mix test`), fix anything the change broke, and update the related
  documentation (README, help text) so it never describes stale
  behavior.

## Things that are deliberately out of scope

No MCP, no session persistence, no retries/backoff, no Anthropic
provider, no context compaction yet (see README "Next steps"). The
`mlx_native` and `duckdb_native` packages from the OCaml tree were
deliberately not ported. If a task touches one of those, confirm scope
before building it.
