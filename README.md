# pi (Erlang)

A native Erlang/OTP 29 port
[`@earendil-works/pi-agent-core`](https://github.com/earendil-works/pi/tree/main/packages/agent):
an agent runtime + TUI.

It is a small, readable agent runtime rather than a full product:

- a typed transcript (`system`, `user`, `assistant`, `tool_result`, plus
  custom messages)
- a streaming assistant protocol (`assistant_start` → `text_delta` →
  `toolcall_end` → `assistant_done`)
- a turn loop with tool execution, hooks, steering, follow-up queues, and
  early termination
- sequential and parallel tool execution with `Task`s
- a stateful `Agent` GenServer with async runs, event subscription,
  queueing, and cooperative abort
- an OpenAI-compatible streaming provider
- filesystem/shell tools (`read_file`, `write_file`, `bash`)
- local Qwen3 embedding/reranking (`qwen`): Qwen3-Embedding-0.6B and
  Qwen3-Reranker-0.6B through an external MLX inference helper port,
  with Hugging Face Hub cache reuse and on-demand download
- 59 eunit tests: 13 agent-runtime, 15 TUI, 4 agent_llm, 10 baymax, and
  17 qwen tests
- pure Erlang/OTP; the runtime uses only OTP standard libraries
  (built-in `json`, `inets`/`httpc`, `gen_server`, `ssl`)

## Quick start

Configuration is read from the environment and, as a fallback, from a `.env`
file in the working directory (real environment variables win). The original
`.env` is not committed — create your own:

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
rebar3 fmt          # erlfmt, print width 80
rebar3 shell        # then: baymax_app:run()  (needs a TTY)
# or build the escript:
rebar3 escriptize && _build/default/bin/baymax
```

The local Qwen models require an external inference helper (MLX/ONNX)
exposed via `QWEN_INFERENCE_HELPER`; without it the embedding/reranking
API raises `{qwen_port, no_helper}` and integration tests skip.

## Project layout

```
.
├── rebar.config          # rebar3 umbrella: five apps under apps/
├── config/sys.config     # runtime config
└── apps/
    ├── agent_core/       # fundamental agent building blocks
    │   └── lib/agent_core/
    │       ├── message.ex       # transcript message structs + constructors
    │       ├── tool.ex          # the Tool struct (name, schema, execute, ...)
    │       ├── json_schema.ex   # small JSON Schema validator for tool args
    │       ├── schema.ex        # JSON Schema builders used by tool definitions
    │       ├── agent.ex         # stateful Agent GenServer (async prompt/abort)
    │       ├── loop.ex          # the turn loop: scheduling, steering, hooks
    │       ├── tool_runner.ex   # sequential/parallel tool execution
    │       ├── signal.ex        # cooperative abort flag on :atomics
    │       ├── builtin_tools.ex # assembles the default tool set
    │       ├── application.ex   # starts the task supervisor
    │       └── builtin_tools/   # one file per tool
    │           ├── tool_helpers.ex  # shared arg access + path resolution
    │           ├── read_file.ex
    │           ├── write_file.ex
    │           └── bash.ex
    ├── agent_llm/        # connects LLMs to the agent (depends on agent_core)
    │   └── lib/agent_llm/
    │       ├── dotenv.ex # minimal .env loader (KEY=VALUE, comments, quotes)
    │       ├── sse.ex    # incremental SSE line parser
    │       ├── openai.ex # streaming Chat Completions provider (stream_fn)
    │       └── openai/
    │           └── stream.ex # SSE accumulation, tool-call/usage mapping
    ├── agent_tui/        # the terminal UI
    │   └── lib/agent_tui/
    │       ├── terminal.ex        # raw terminal: fd-0 port input, stty,
    │       │                      # latin1 stdio encoding
    │       ├── virtual_terminal.ex # in-memory terminal for tests
    │       ├── tui.ex             # the Tui GenServer: render loop, focus,
    │       │                      # input listeners, component state
    │       ├── tui_alt_screen.ex  # alt-screen TUI (1049/2026, sync output)
    │       ├── component.ex       # component handle (state in the TUI GenServer)
    │       ├── env.ex             # render-time journal env (component_state)
    │       ├── layout.ex          # explicit layout tree + scroll + compositing
    │       ├── scroll_view.ex     # scroll state (follow-end, clamping, paging)
    │       ├── theme.ex           # truecolor palette + ANSI-safe line painting
    │       ├── markdown.ex        # markdown renderer (incl. GFM tables)
    │       ├── sidebar.ex         # right rail: title, context, session, tools
    │       ├── composer.ex        # input box with accent prompt and footer slots
    │       ├── message_panel.ex   # left-rail, raised background for blocks
    │       ├── utils.ex           # styled-string width/slice/wrap helpers
    │       ├── width.ex           # pure East-Asian/zero-width table
    │       └── ...                # text, box, spacer, loader, select_list,
    │                               # input, editor, keybindings, keys,
    │                               # stdin_buffer, word_navigation
    └── baymax/            # the app (depends on the other three)
        └── lib/baymax/
            ├── config.ex        # env/.env → model + stream_fn
            ├── fmt.ex           # styling aliases + duration/home formatting
            ├── palette_view.ex  # command palette: filter input + select list
            ├── transcript.ex    # streaming transcript view over agent events
            ├── web_search.ex    # Tavily web search (registered when key set)
            └── app.ex           # composition root: components, layout, run loop
    └── qwen/              # local Qwen3 embedding + reranking
        └── lib/qwen/
            ├── hub.ex          # HF Hub cache layout, download, locate/ensure
            ├── safetensors.ex  # safetensors header parse + tensor load
            ├── tokenizer.ex    # byte-level BPE (NFC, pretokenizer, merges)
            ├── transformer.ex  # Qwen3 dense forward pass (Nx.Defn)
            └── model.ex        # embed / rerank over transformer + tokenizer
```

`agent_core`'s `Application` starts only a task supervisor (prompt runs
and parallel tool tasks). The `Agent` itself is a GenServer owning its
messages, listeners, and queues; on the TUI side all widget state lives
inside the TUI GenServer. There is no ETS or shared mutable state
anywhere.

## agent_tui

`agent_tui` is a port of pi's terminal UI to Elixir components:

- **`AgentTui.Tui`** is a GenServer that owns the render loop, the
  component registry (all widget state), a focus target, and raw-mode
  stdin. Components call `request_render` (a message to the TUI
  process, callable from anywhere); input listeners return `:consume`
  or `:continue`.
- **`AgentTui.Component`** is the component handle:
  `%Component{id, module, tui}`; modules are registered with
  `Tui.register(tui, module, opts)` and implement `init(opts)`,
  `render(state, width, env)`, and `handle_input(state, data, env)`.
  State is mutated with `Component.update/2` (a cast into the TUI
  journal, applied before the next render) and read from outside with
  `Component.state/1` or during render via `Env.component_state/2`.
- **Widgets**: `Text`, `Box`, `Spacer`, `Loader`, `SelectList`, `Input`,
  `Editor` (multi-line, word wrap, scrolling, visual movement),
  `Markdown`, `Sidebar`, `Composer`, `MessagePanel`.
- **Rendering model**: components return styled strings and never position
  the cursor; the cursor line carries the `\e_pi:c\a` marker and `Tui`
  resolves it. Measure text with `AgentTui.Utils.visible_width`, wrap/slice
  with the `Utils` helpers — never `String.length` on styled strings.
  `AgentTui.Width` is the pure East-Asian-width table; segmentation is
  `String.graphemes/1`.
- **Input**: `AgentTui.Keys` parses legacy escape sequences;
  `AgentTui.Keybindings` matches raw sequences against named bindings
  (backspace, ctrl+left, ...). The Kitty keyboard protocol and click
  handling are out of scope; SGR and legacy X10 mouse reports are buffered
  and the wheel scrolls the primary viewport.

**Terminal on the BEAM**: the BEAM has no controlling terminal — fd 0/1
_are_ the terminal. `Terminal` therefore reads stdin through
`Port.open({:fd, 0, 1}, [:binary, :in])`, targets `stty` at the real tty
device (resolved via `ps -o tty=`), and switches the standard io device to
`encoding: :latin1` while running so styled output is byte-transparent
UTF-8 (the io protocol would otherwise double-encode it); the original
encoding is restored on cleanup.

**Alt-screen stack** (used by the `baymax` app):

- **`AgentTui.TuiAltScreen`** swaps the inline renderer for a fixed-viewport
  one: enter/exit writes the 1049 alt-screen, autowrap-off, SGR mouse
  tracking (1000/1006), and synced-output (2026) sequences; each frame
  diffs against the previous screen and rewrites only changed rows. It
  renders **only on `request_render`** — anything that must tick calls
  `request_render` from a process or event handler.
- **`AgentTui.Layout`** is an explicit layout tree (`{:leaf, c}` /
  `{:vstack, gap, entries}` / `{:hstack, gap, entries}` / `{:scroll, child,
  sv}`); entries are `{tree, opts}` pairs with `basis` / `grow` / `shrink`
  / `visible` (closures) / `bg` opts. Visibility is decided per frame by
  closures reading registered component state — never rebuild the tree
  per update.
- **`AgentTui.ScrollView`** is pure scroll state: follow-end, clamping, and
  `scroll_by`/`scroll_to` semantics. The alt-screen TUI binds
  pageUp/pageDown/ctrl+home/ctrl+end and the mouse wheel (SGR and legacy
  X10, 3 lines per notch) to the primary scroll view.
- **`AgentTui.Theme`** is the shared truecolor palette (Tokyo Night-style)
  plus `paint_line`, which re-opens a base style after every SGR reset.

## baymax

The `baymax` app is the personal agent: an opencode-style full-screen chat
client over the same `Agent` runtime:

```
┌ transcript (scrollable, markdown) ──┐  ┌ session title ──────┐
│ ▌ user prompt                       │  │ Context             │
│ ▌ assistant reply + GFM tables      │  │  32.0K   25%  $0.05 │
│ ✓ tool rows                         │  │ Session   1m 03s    │
│                                     │  │ Tools               │
│                                     │  │  ● read_file        │
│                                     │  │ Workspace           │
│                                     │  │  ~/code/erl/pi      │
❯ input editor                        │  └─────────────────────┘
  BUILD · enter send        model name│
└─────────────────────────────────────┘
```

- streaming markdown rendering of assistant replies, including GFM tables
- the `Thinking…` loader remains after a turn as a static `✻ Thought (Xs)`
  record above the composer until the next message
- thought blocks keep their streamed reasoning text in the transcript,
  under a `✻ Thought (duration)` header
- the builtin tools (`read_file`, `write_file`, `bash`) plus `web_search`
  (when `TAVILY_API_KEY` is set) rendered as pending/ok/error rows
- a right sidebar with live context tokens, percent, cost, session time,
  tools, and workspace (real runtime data from assistant `usage`)
- `Ctrl+P` command palette (`/help`, `/clear`, `/quit`)
- `Esc` aborts a running turn: the task is marked aborted at once and the
  composer is ready for the next message
- errors and aborts rendered in place (red), Ctrl+C exits

It is a thin composition: an `{:hstack, ...}` of the chat column and a
42-column sidebar. The chat column is a `{:vstack, ...}`
(`Scroll[transcript]` + loader + palette + composer) whose entries'
visibility is driven by a registered flags component (read per frame via
`Env.component_state/2`), plus an `Agent.subscribe` listener that
appends components to the transcript container.

## qwen

The `qwen` app runs Qwen3-Embedding-0.6B and Qwen3-Reranker-0.6B fully
locally (no Python, no network at inference time) on Apple Silicon
through Emily, the Elixir bindings for MLX:

```elixir
alias Qwen.Model

m = Model.load_embedding()
v = Model.embed(m, "What is the capital of France?", instruct: "Given a web search query, retrieve relevant passages that answer the query")
# => 1024 floats, L2-normalized (last-token pooling)

r = Model.load_reranker()
Model.rerank(r, "What is the capital of France?", "The capital of France is Paris.")
# => 0.99984 (P(relevant), sigmoid of yes/no logits)
Model.rerank_batch(r, query, documents)
```

- **`Qwen.Hub`** speaks the standard `huggingface_hub` cache layout
  (`HF_HUB_CACHE`/`HF_HOME`/`XDG_CACHE_HOME`, `refs`/`blobs`/`snapshots`,
  sha256-addressed blobs, symlinked snapshots), so a cache warmed by any
  other HF stack is reused as-is; `ensure!/2` downloads only missing
  files.
- **`Qwen.Tokenizer`** is a faithful port of pi's byte-level BPE: NFC
  normalization (stdlib `String.normalize/2`), the GPT-2-style
  pretokenizer, ranked merges, and added-token splitting. It passes the
  same 45-case reference suite as the OCaml original.
- **`Qwen.Transformer`** is the Qwen3 dense forward pass (GQA attention
  with q/k RMSNorm, RoPE, SwiGLU MLP) as a single `Nx.Defn` graph.
  Weights default to `Emily.Backend` (MLX); pass `backend:
  Nx.BinaryBackend` to run on CPU. The layer loop runs at trace time via
  `deftransform` (bare lists are not valid `defn` inputs, so layers
  travel as an index-keyed map).
- **`Qwen.Model`** composes them: `embed/embed_batch` (last-token pool +
  L2 norm, `Instruct: ...\nQuery:` prefixing) and `rerank/rerank_batch`
  (official reranker prompt, sigmoid over the `yes`/`no` logits). Note
  the OCaml original's reranker suffix constant was corrupted on disk;
  this port uses the official Qwen3-Reranker suffix.

## The mental model

The port keeps pi's two most important boundaries:

```
AgentMessage[] ──transform_context──▶ AgentMessage[]
               ──convert_to_llm─────▶ LLM messages ──stream_fn──▶ provider
```

1. **`AgentCore.Message` structs** are the transcript type. Custom app
   messages go through the `%AgentCore.Message.CustomMessage{kind,
   payload, timestamp}` escape hatch.
2. **`stream_fn`** is the only provider-facing interface. It receives an
   `llm_context` (messages + tools) and pushes `assistant_event`s through a
   callback. It must never raise: failures are returned as an assistant
   message with `stop_reason: :error` or `:aborted`.
3. **The loop** (`AgentCore.Loop`, run in a task spawned by the Agent)
   owns turn scheduling, tool execution, and event emission.
4. **`AgentCore.Agent`** is a GenServer owning the messages, listeners,
   and the steering/follow-up queues; `prompt`/`continue` are async and
   `prompt_sync`/`continue_sync` block until the run finishes.

### OCaml → Elixir mapping

| OCaml                     | this project                                         |
| ------------------------- | ---------------------------------------------------- |
| `Types.message` variant   | `AgentCore.Message` structs                          |
| `Types.assistant_message` | `%AgentCore.Message.AssistantMessage{}`             |
| `Types.tool`              | `%AgentCore.Tool{}`                                  |
| `Types.stream_fn`         | plain function (`model, context, options, emit`)     |
| `Types.agent_event`       | tagged tuples (`{:text_delta, idx, delta, partial}`) |
| `Agent.run_agent_loop`    | `AgentCore.Loop.run/6` (in a supervised task)        |
| `class Agent`             | `AgentCore.Agent` GenServer                          |
| `Types.abort`             | `AgentCore.Signal` (cooperative flag on `:atomics`)  |
| `Eio.Fiber.all` for tools | `Task.Supervisor` / `Task`                           |
| `'a ref`                  | unnecessary — GenServer/Agent state, process mailboxes |
| objects (`#method`)       | modules + `%Component{id, module, tui}` dispatch     |
| `uuseg` / `uucp`          | `String.graphemes/1` / `AgentTui.Width`              |

## A minimal agent

```elixir
alias AgentCore.{Agent, BuiltinTools, Message, Model}
alias AgentLlm.OpenAI

model = %Model{
  model_id: "gpt-4.1-mini",
  model_name: "GPT-4.1 mini",
  provider: "openai",
  api: "openai",
  base_url: "https://api.openai.com/v1",
  context_window: 128_000,
  max_tokens: 16_384
}

stream_fn = OpenAI.create(api_key: System.get_env("OPENAI_API_KEY"))

{:ok, agent} =
  Agent.start_link(
    system_prompt: "You are a concise coding agent.",
    model: model,
    tools: BuiltinTools.create(),
    stream_fn: stream_fn
  )

_unsubscribe =
  Agent.subscribe(agent, fn
    {:message_update, _msg, {:text_delta, _idx, delta, _partial}} ->
      IO.write(delta)

    {:tool_execution_start, _id, name, args} ->
      IO.puts("\n[tool] #{name} #{inspect(args)}")

    {:message_end, %Message.AssistantMessage{}} ->
      IO.puts("")

    _ ->
      :ok
  end)

Agent.prompt(agent, "List the files in this directory.")
# or, blocking until the run finishes:
# Agent.prompt_sync(agent, "List the files in this directory.")
```

Prompting again while a run is still in flight raises
(`Agent.streaming?/1` reports the in-flight state).

`OpenAI.create/1` defaults `api_key:` to `System.get_env("OPENAI_API_KEY")`.
The `Agent` can also supply a key per run via `api_key:` or `get_api_key:`;
the provider prefers the per-run value when present. The baymax app resolves
`API_KEY` / `BASE_URL` / `MODEL` from the environment with a `.env` fallback
(see `AgentLlm.Dotenv`).

## Defining a tool

A tool is a JSON Schema plus a function:

```elixir
alias AgentCore.{BuiltinTools, Schema, Tool}

word_count =
  Tool.build(
    "word_count",
    "Count the words in a UTF-8 file.",
    Schema.obj([{"path", Schema.str(description: "File path")}],
      required: ["path"]
    ),
    fn context ->
      path = BuiltinTools.ToolHelpers.string_arg(context.args, "path")
      content = File.read!(path)

      words =
        content
        |> String.split(" ")
        |> Enum.reject(&(String.trim(&1) == ""))
        |> length()

      Tool.text("#{words} words", details: %{"words" => words})
    end
  )
```

Tools can:

- return `Tool.text/2` or construct the `ToolResultMessage` directly;
- set `is_error: true` without raising;
- set `terminate: true` to stop the loop when **every** result in the batch
  does;
- raise on failure — the loop converts the exception into an error tool
  result (prefer staying inside the tool-result protocol).

Argument validation happens before `execute`. The bundled validator
supports `type`, `required`, `properties`, `additionalProperties`, `items`,
`enum`, `const`, numeric bounds, string lengths, `allOf`, and `anyOf`. It is
intentionally small; swap in a full JSON Schema library if you need one.

## Event flow

A text-only prompt:

```
:agent_start
:turn_start
{:message_start/end,  user}
{:message_start,      assistant}
{:message_update, ... text deltas}
{:message_end,        assistant}
{:turn_end, ...}
{:agent_end, result}
```

A tool-using prompt:

```
...
{:message_end,        assistant (contains tool calls)}
{:tool_execution_start, id, name, args}
{:tool_execution_end, id, name, result, is_error, duration}
{:message_start/end,  tool_result}
:turn_start           next turn
{:message_start/end,  assistant}
{:turn_end, ...}
{:agent_end, result}
```

Notes:

- `message_update` is emitted only for assistant messages.
- `agent_end` is the last event; listeners are functions (called
  synchronously) or pids (sent `{:agent_event, event}`).
- `Agent.subscribe/2` returns an unsubscribe function.
- `Agent.streaming?/1` and friends are updated before listeners run.

## Hooks

```elixir
{:ok, agent} =
  Agent.start_link(
    model: model,
    stream_fn: stream_fn,
    before_tool_call: fn context, _signal ->
      if context.call.name == "bash" do
        %{block: true, block_reason: "bash is disabled", block_terminate: false}
      else
        nil
      end
    end,
    finish_turn: fn _turn, _signal -> :end end
  )
```

`finish_turn` mirrors pi's decisions: `:end` stops after `turn_end`,
`:continue` forces one more provider request, `nil` is normal scheduling.

The low-level loop also accepts `transform_context` (prune/compact/inject
before conversion) and `convert_to_llm` (drop UI-only messages).

## Steering and follow-up queues

```elixir
Agent.steer(agent, Message.user("Stop and do this instead."))
Agent.follow_up(agent, Message.user("After you finish, write a summary."))
Agent.prompt(agent, "Start the task.")

Agent.clear_steering_queue(agent)
Agent.clear_follow_up_queue(agent)
Agent.clear_all_queues(agent)
```

Queue modes: `:one_at_a_time` (default) injects one queued message per
drain point; `:all` injects every queued message at once. Set them with
`steering_mode:` / `follow_up_mode:` at start.

Steering is polled after a turn's tool results. Follow-up is polled only
when the agent would otherwise stop. This is the same two-queue design as
pi.

## Adding a provider

A provider is just a function. The Anthropic Messages API, for example, can
be implemented by translating the transcript, sending an SSE request, and
emitting the same events:

```elixir
def my_provider(model, context, options, emit) do
  # 1. convert context.messages to the provider wire format
  # 2. stream the response
  # 3. emit {:assistant_start, ...} / {:text_start, ...} / {:text_delta, ...}
  # 4. return the final %AssistantMessage{}
  # Never raise: encode failures as stop_reason: :error / :aborted.
end
```

The OpenAI provider in `apps/agent_llm/lib/agent_llm/openai.ex` is a
complete reference (SSE parsing, tool-call accumulation, usage mapping).
The agent test suite contains a small scripted provider (`Scripted`) that
shows the smallest possible implementation.

## Design notes and differences from pi

These are deliberate scope choices, not accidents:

- **Tool declarations live on the request context** (`llm_context.tools`)
  rather than in system messages with add/remove patches.
- **Abort is cooperative.** `AgentCore.Signal` is a flag on `:atomics`
  checked by providers and tools; it is not a process kill. The loop still
  checks it between tool calls and stream chunks.
- **JSON Schema validation is a subset**, not a full implementation.
- **Costs are not computed.** Token usage is tracked; `cost_usd` is zero.
- **No MCP, codemode, proxy, session persistence, or retries yet.** Those
  are natural next modules.
- **The historical quirk is fixed**: `duration_ms` fields hold real
  milliseconds (integer), unlike the OCaml/TS originals which stored
  seconds there.

The agent loop runs in a process spawned (under `AgentCore.TaskSup`)
by `Agent.prompt`/`continue`; the `*_sync` variants block until the run
finishes. Parallel tool calls fork further tasks. This keeps event
ordering easy to reason about: `tool_execution_end` follows completion
order, while persisted tool-result messages remain in assistant source
order, matching pi.

## Next steps

1. **Session persistence** — serialize `Agent.get_messages/1` to JSONL and
   reload it on startup.
2. **Anthropic provider** — reuse `stream_fn`; map thinking blocks and tool
   use.
3. **Context compaction** — implement `transform_context` with token
   estimates.
4. **MCP** — wrap MCP tools as `%AgentCore.Tool{}` values.
5. **Retries/backoff** — wrap `stream_fn`; keep the no-raise contract.
6. **More tools** — `edit_file`, `glob`, `grep`, `apply_patch`.

## License

MIT (same as pi).
