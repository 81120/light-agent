# pi (Erlang)

A native Erlang/OTP port of
[`@earendil-works/pi-agent-core`](https://github.com/earendil-works/pi/tree/main/packages/agent),
originally ported to OCaml and then to Elixir: an agent runtime + TUI.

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
- filesystem/shell tools (`read_file`, `write_file`, `bash`)
- a local Qwen3 embedding/reranking client (`qwen`): Hugging Face Hub
  cache reuse plus a length-prefixed JSON port to an external inference
  helper
- 60 eunit tests: 13 agent-runtime, 4 LLM, 16 TUI, 10 baymax, 17 qwen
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
rebar3 shell          # then: baymax_app:run()  (needs a TTY)
# or build the escript:
rebar3 escriptize && _build/default/bin/baymax
```

The local Qwen models require an external inference helper (MLX/ONNX)
whose executable path is given by `QWEN_INFERENCE_HELPER`; without it
`qwen_port:available/0` is `false`, `qwen_model` calls raise
`{qwen_port, no_helper}`, and the integration tests skip.

## Project layout

```
.
├── rebar.config          # rebar3 umbrella: five apps under apps/
├── config/sys.config     # runtime config
└── apps/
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
    │   └── pi_bash.erl
    ├── agent_llm/        # connects LLMs to the agent (depends on agent_core)
    │   ├── pi_dotenv.erl       # minimal .env loader (KEY=VALUE, comments)
    │   ├── pi_sse.erl          # incremental SSE line parser
    │   ├── pi_openai.erl       # streaming Chat Completions provider
    │   └── pi_openai_stream.erl# SSE accumulation, tool-call/usage mapping
    ├── agent_tui/        # the terminal UI (incl/pi_tui.hrl state record)
    │   ├── pi_terminal.erl         # raw terminal: fd-0 port, stty, latin1
    │   ├── pi_virtual_terminal.erl # in-memory terminal for tests
    │   ├── pi_tui.erl              # the TUI GenServer: render loop, focus,
    │   │                           # input listeners, component state
    │   ├── pi_tui_alt_screen.erl   # alt-screen TUI (1049/2026, sync output)
    │   ├── pi_tui_render.erl       # inline frame diffing
    │   ├── pi_component.erl        # component handle (state in the TUI)
    │   ├── pi_env.erl              # render-time journal env
    │   ├── pi_layout.erl           # explicit layout tree + compositing
    │   ├── pi_scroll_view.erl      # scroll state (follow-end, clamping)
    │   ├── pi_theme.erl            # truecolor palette + ANSI-safe painting
    │   ├── pi_markdown*.erl        # parse + render (incl. GFM tables)
    │   ├── pi_sidebar.erl          # right rail: title, context, tools
    │   ├── pi_composer.erl         # input box with accent prompt + footer
    │   ├── pi_message_panel.erl    # raised background for message blocks
    │   ├── pi_utils.erl            # styled-string width/slice/wrap helpers
    │   ├── pi_width.erl            # pure East-Asian/zero-width table
    │   └── ...                     # text, box, spacer, loader, select_list,
    │                               # input, editor*, keybindings, keys*,
    │                               # stdin_buffer, word_navigation, ansi,
    │                               # truncate, wrap, winch_handler
    ├── baymax/           # the app (depends on the other three)
    │   ├── baymax_config.erl       # env/.env → model + provider
    │   ├── baymax_fmt.erl          # styling aliases + duration formatting
    │   ├── baymax_flags.erl        # per-frame visibility flags component
    │   ├── baymax_palette_view.erl # command palette: filter + select list
    │   ├── baymax_transcript.erl   # streaming view over agent events
    │   ├── baymax_web_search.erl   # Tavily web search (when key set)
    │   ├── baymax_app.erl          # composition root: components, run loop
    │   └── baymax.erl              # escript entry point
    └── qwen/             # local Qwen3 embedding + reranking client
        ├── qwen_hub.erl         # HF Hub cache layout, locate/ensure
        ├── qwen_safetensors.erl # safetensors header parse + tensor load
        ├── qwen_tokenizer.erl   # byte-level BPE (NFC, pretokenizer, merges)
        ├── qwen_port.erl        # length-prefixed JSON port to the helper
        └── qwen_model.erl       # embed / rerank over the helper
```

`agent_core`'s application starts only `pi_core_sup`, a dynamic
supervisor for prompt runs and parallel tool tasks. The `Agent` itself is
a GenServer owning its messages, listeners, and queues; on the TUI side
all widget state lives inside the TUI GenServer. There is no ETS or
shared mutable state anywhere.

Cross-module access to the TUI state record goes through
`apps/agent_tui/include/pi_tui.hrl`; see AGENTS.md for why native records
(`-record #state{}`) must not cross module boundaries.

## agent_tui

`agent_tui` is a port of pi's terminal UI to Erlang components:

- **`pi_tui`** is a GenServer that owns the render loop, the component
  registry (all widget state), a focus target, and raw-mode stdin.
  Components call `pi_tui:request_render/1` (a message to the TUI
  process, callable from anywhere); input listeners return `consume`,
  `continue`, or `{rewrite, Data}`.
- **`pi_component`** is the component handle:
  `#{id, module, tui}`; modules are registered with
  `pi_tui:register(Tui, Module, Opts)` and implement `init(Opts)`,
  `render(State, Width, Env)`, and `handle_input(State, Data, Env)`.
  State is mutated with `pi_component:update/2` (a cast into the TUI
  journal, applied before the next render) and read from outside with
  `pi_component:state/1` or during render via
  `pi_env:component_state/2`.
- **Widgets**: `pi_text`, `pi_box`, `pi_spacer`, `pi_loader`,
  `pi_select_list`, `pi_input`, `pi_editor` (multi-line, word wrap,
  scrolling, visual movement), `pi_markdown`, `pi_sidebar`,
  `pi_composer`, `pi_message_panel`.
- **Rendering model**: components return styled binaries and never
  position the cursor; the cursor line carries the `\e_pi:c\a` marker and
  `pi_tui` resolves it. Measure text with `pi_utils:visible_width/1`,
  wrap/slice with `pi_utils`/`pi_wrap`/`pi_truncate` — never
  `byte_size/1` on styled strings. `pi_width` is the pure East-Asian
  wide/fullwidth + zero-width table; segmentation is
  `pi_utils:graphemes/1`.
- **Input**: `pi_keys` parses legacy escape sequences;
  `pi_keybindings`/`pi_keys:matches_key/2` match named bindings
  (backspace, ctrl+left, ...). SGR and legacy X10 mouse reports are
  buffered and the wheel scrolls the primary viewport.

**Terminal on the BEAM**: the BEAM has no controlling terminal — fd 0/1
_are_ the terminal. `pi_terminal` therefore reads stdin through
`open_port({fd, 0, 1}, [binary, in])`, targets `stty` at the real tty
device (resolved via `ps -o tty=`), and switches the standard io device
to `encoding: latin1` while running so styled output is byte-transparent
UTF-8 (the io protocol would otherwise double-encode it); the original
encoding is restored on cleanup.

**Alt-screen stack** (used by the `baymax` app):

- **`pi_tui_alt_screen`** swaps the inline renderer for a fixed-viewport
  one: enter/exit writes the 1049 alt-screen, autowrap-off, SGR mouse
  tracking (1000/1006), and synced-output (2026) sequences; each frame
  diffs against the previous screen and rewrites only changed rows. It
  renders **only on `request_render`** — anything that must tick calls
  `pi_tui:request_render/1` from a process or event handler.
- **`pi_layout`** is an explicit layout tree (`{leaf, C}` /
  `{vstack, Gap, Entries}` / `{hstack, Gap, Entries}` /
  `{scroll, Child, ScrollView}`); entries are `{Tree, Opts}` pairs with
  `basis` / `grow` / `shrink` / `visible` (closures) / `bg` opts.
  Visibility is decided per frame by closures reading registered
  component state — never rebuild the tree per update.
- **`pi_scroll_view`** is pure scroll state: follow-end, clamping, and
  `scroll_by`/`scroll_to` semantics. The alt-screen TUI binds
  pageUp/pageDown/ctrl+home/ctrl+end and the mouse wheel (SGR and legacy
  X10, 3 lines per notch) to the primary scroll view.
- **`pi_theme`** is the shared truecolor palette (Tokyo Night-style) plus
  `paint_line`, which re-opens a base style after every SGR reset.

## baymax

The `baymax` app is the personal agent: an opencode-style full-screen
chat client over the same `Agent` runtime:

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

It is a thin composition: an `{hstack, ...}` of the chat column and a
42-column sidebar. The chat column is a `{vstack, ...}`
(`Scroll[transcript]` + loader + palette + composer) whose entries'
visibility is driven by the registered `baymax_flags` component (read per
frame via `pi_env:component_state/2`), plus a `pi_agent:subscribe/2`
listener that appends components to the transcript container.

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
- **`qwen_tokenizer`** is a faithful port of pi's byte-level BPE: NFC
  normalization, the GPT-2-style pretokenizer, ranked merges, and
  added-token splitting. It passes the same 45-case reference suite as
  the OCaml original (skipped when the snapshot is not cached).
- **`qwen_safetensors`** parses the header and loads raw tensor binaries.
- **`qwen_port`** speaks length-prefixed JSON (`{packet, 4}`) to the
  executable named by `QWEN_INFERENCE_HELPER`; without it,
  `available/0` is `false`.
- **`qwen_model`** composes them: `embed/2,3` and `embed_batch/2`
  (last-token pool + L2 norm, `Instruct: ...\nQuery:` prefixing) and
  `rerank/3`/`rerank_batch/3` (official reranker prompt, sigmoid over
  the `yes`/`no` logits). Note the OCaml original's reranker suffix
  constant was corrupted on disk; this port uses the official
  Qwen3-Reranker suffix.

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

### OCaml → Erlang mapping

| OCaml                     | this project                                     |
| ------------------------- | ------------------------------------------------ |
| `Types.message` variant   | maps from `pi_message`                           |
| `Types.assistant_message` | `#{type => assistant, content, stop_reason, ...}`|
| `Types.tool`              | map from `pi_tool:build/4,5`                     |
| `Types.stream_fn`         | `fun(Model, Context, Options, Emit)`             |
| `Types.agent_event`       | tagged tuples (`{text_delta, Idx, Delta, Partial}`) |
| `Agent.run_agent_loop`    | `pi_loop:run/6` (in a supervised process)        |
| `class Agent`             | `pi_agent` GenServer                             |
| `Types.abort`             | `pi_signal` (cooperative flag on `:atomics`)     |
| `Eio.Fiber.all` for tools | `pi_core_sup` dynamic supervisor / `spawn`       |
| `'a ref`                  | unnecessary — GenServer state, process mailboxes |
| objects (`#method`)       | modules + `#{id, module, tui}` dispatch          |
| `uuseg` / `uucp`          | `pi_utils:graphemes/1` / `pi_width`              |

## A minimal agent

```erlang
Model = pi_model:new([
    {model_id, <<"gpt-4.1-mini">>},
    {model_name, <<"GPT-4.1 mini">>},
    {provider, <<"openai">>},
    {api, <<"openai">>},
    {base_url, <<"https://api.openai.com/v1">>},
    {context_window, 128000},
    {max_tokens, 16384}
]),
StreamFn = pi_openai:create().

{ok, Agent} = pi_agent:start_link([
    {system_prompt, <<"You are a concise coding agent.">>},
    {model, Model},
    {tools, pi_builtin_tools:create()},
    {stream_fn, StreamFn}
]),

Unsubscribe = pi_agent:subscribe(Agent, fun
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
%% pi_agent:prompt_sync(Agent, <<"List the files in this directory.">>).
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
before conversion) and `convert_to_llm` (drop UI-only messages).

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
- **No MCP, codemode, proxy, session persistence, or retries yet.** Those
  are natural next modules.
- **The historical quirk is fixed**: `duration_ms` fields hold real
  milliseconds (integer), unlike the OCaml/TS originals which stored
  seconds there.

The agent loop runs in a process spawned (under `pi_core_sup`) by
`pi_agent:prompt/2`/`continue/1`; the `*_sync` variants block until the
run finishes. Parallel tool calls fork further processes. This keeps
event ordering easy to reason about: `tool_execution_end` follows
completion order, while persisted tool-result messages remain in
assistant source order, matching pi.

## Next steps

1. **Session persistence** — serialize `pi_agent:messages/1` to JSONL and
   reload it on startup.
2. **Anthropic provider** — reuse `stream_fn`; map thinking blocks and tool
   use.
3. **Context compaction** — implement `transform_context` with token
   estimates.
4. **MCP** — wrap MCP tools as `pi_tool` maps.
5. **Retries/backoff** — wrap `stream_fn`; keep the no-raise contract.
6. **More tools** — `edit_file`, `glob`, `grep`, `apply_patch`.

## License

MIT (same as pi).
