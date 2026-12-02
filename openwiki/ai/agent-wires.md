---
type: feature subsystem
title: "Chat wires: the ChatAgent seam, pi and ACP"
description: How a chat talks to its agent — the one seam at the conversation (AgentSays, AgentLink, ChatAgent), with pi's RPC mode and ACP's JSON-RPC as its two adapters, and the process plumbing (LoginShell, ChildProcess, LineProcess) both run on.
tags: [ai, agents, chat, acp, pi, rpc, json-rpc, child-process, permissions, security]
verified:
  - by: openwiki/0.7.2
    at: 2026-12-02T05:11:14.180Z
sources:
  - id: openwiki-source-02271753f6518198fb2d0cad
    resource: repo://docs/design/agents.md
  - id: openwiki-source-d5aa4c23d7f55f5b32fc1e03
    resource: repo://Sources/Search/ACP.swift
  - id: openwiki-source-926bbe61711a3179c70f8dbd
    resource: repo://Sources/Search/AgentTools.swift
  - id: openwiki-source-8600bc64ed065bf24bf7ab41
    resource: repo://Sources/Search/ChatAgent.swift
  - id: openwiki-source-5e71079e43cffa950de2129a
    resource: repo://Sources/Search/ChatPi.swift
  - id: openwiki-source-bc5fc1eedc4246886cb78fc6
    resource: repo://Sources/Search/Chats.swift
  - id: openwiki-source-c346babaa691afab240952e0
    resource: repo://Sources/Search/ChildProcess.swift
  - id: openwiki-source-cf530fe6db35402887462dda
    resource: repo://Sources/Search/LineProcess.swift
  - id: openwiki-source-f53d026d3fc64ecd6ea286f0
    resource: repo://Sources/Search/LoginShell.swift
  - id: openwiki-source-0a85cdb89a4ba1d1a9ba09e3
    resource: repo://Sources/Search/Pi.swift
  - id: openwiki-source-d45f68efde7801d94b7e75d2
    resource: repo://Sources/Search/Suggestions.swift
  - id: openwiki-source-747ece0745dc98dfe6f66201
    resource: repo://Tests/fixtures/scripted-acp-agent.py
  - id: openwiki-source-49df7104ed7745fbde65f368
    resource: repo://Tests/SearchTests/ACPChatTests.swift
  - id: openwiki-source-3be475bbc8ea3a2574401a90
    resource: repo://Tests/SearchTests/ACPLiveTests.swift
  - id: openwiki-source-d2b2dccb68809c4458266b58
    resource: repo://Tests/SearchTests/ACPTests.swift
  - id: openwiki-source-9ce6081a43f70c0ea8de546c
    resource: repo://Tests/SearchTests/ChatTests.swift
  - id: openwiki-source-74a2172825d560dbd32384a6
    resource: repo://Tests/SearchTests/PiTranscripts.swift
  - id: openwiki-source-73e337c6b77d2bf082a8968c
    resource: repo://Tests/SearchTests/ScriptedPi.swift
generated: { by: "openwiki/0.7.2", at: "2026-12-02T05:11:14.180Z" }
---

# Chat wires: the ChatAgent seam, pi and ACP

A chat in the sidebar doesn't talk to a model. It talks to an *agent* — a program of its own: pi by default, or any ACP agent found on the person's Mac — through one seam drawn at the conversation. `AgentSays` is everything the agent says, in the order it says it, as the chat draws it; `AgentLink` is what the chat asks of a running one; `ChatAgent` is how one is started and named. Both adapters meet that seam — pi in its RPC mode (`ChatPi.swift`), ACP as its client (`ACP.swift`) — and each hides its own wire behind it. Every rule of the chat — busy, settled, "Stopped.", the asks before an act, pauses, marks — stays in `Chat` (`Chats.swift`); every wire detail stays in its adapter, so a third adapter could join without touching the chat.

The design is [docs/design/agents.md](../../docs/design/agents.md) ("The seam", "ACP, the client side"). The browser tools both adapters deliver — the extension for pi, the MCP server for ACP — are [Browser tools and MCP](browser-tools-and-mcp.md); which agents exist and how they're chosen is [Agents and adapters](agents-and-adapters.md).

## The seam: ChatAgent.swift

Three small types, all of them plain structs or protocols of closures, which is how the tests slot a scripted agent in:

| Type | What it is |
|---|---|
| `AgentSays` | An enum: everything a chat's agent says, on the main actor, in the order it says it |
| `AgentLink` | A protocol: one running agent as the chat holds it — `prompt`, `cancel`, `set`, `name`, `stop` |
| `ChatAgent` | A struct of two closures: the agent's `name`, its `start`, and `title` |

### AgentSays — what the agent says

| Case | What it means |
|---|---|
| `user(String)` | A message of the person's, as it was sent (the chat takes its own `<browser>` context off again when it draws it) |
| `text(id, kind, text, whole, done)` | Words of the answer (`.assistant`) or of its thinking (`.thinking`) in the item `id`: added to it, or put in its place when `whole`; `done` once that item won't change again |
| `done(id)` | The item `id` won't change again |
| `toolStarted(id, name, args)` | A step begun: a browser tool called by `name` with `args` |
| `toolEnded(id, failed, summary, detail)` | The step `id` finished: the line it ends on (`summary`) when it went well, what it said (`detail`) when it failed |
| `line(kind, text)` | The line an answer ends on when it didn't just finish: `.note` ("Stopped.") or `.error` (why the model failed) |
| `settled` | Done with the person's message: nothing more until the next one |
| `session(String)` | The session the chat is kept as, once the agent has one |
| `named(String)` | A name the agent gave the chat |
| `status(String?)` | "Retrying…" while there is nothing new to show; `nil` once there is |
| `options([AgentOption])` | What can be chosen for this chat — its model, how hard it thinks — and what is chosen now, whenever that changes |
| `tool(call, givenUp, reply)` | A call to one of the browser's tools, answered with `reply` **exactly once**; `givenUp` says whether the agent has since given the call up — then it isn't done, whatever was answered meanwhile |
| `cancel` | A tool call the agent gave up on (Stop) while Search was still on it |
| `exit(String?)` | The agent ended, and why if it said. Nothing is heard after it, the link fails from then on, and it may come before `start` returns |

### AgentLink — what the chat asks

- `prompt(text)` — the person's message with the chat's own context ahead of it. Returns once the agent has taken it; what it says comes as `AgentSays`. Throws when it refuses or has ended.
- `cancel()` — the person's Stop: the agent stops what it's doing and settles.
- `set(option, to:)` — one of its options set; the options follow as `.options`.
- `name(title)` — the chat's name, kept with the session where the agent keeps one.
- `stop()` — let go of it: the agent is asked to end, and `.exit` follows.

### ChatAgent — how one is started and named

- `name` — as the chat says it: "Starting pi…", "pi stopped."
- `start(chat, session, hear)` — the agent started on `session`, or on a new one when it is nil or the agent no longer has it, with `hear` told everything it says from then on, **the session's history first**. `chat` is the chat's id, which an agent that keeps sessions by folder runs in.
- `title(words, page)` — a chat's name in a few words, from its first message and the page it was sent on; nil when none came.

What a start says before it returns is the session's history, as it was said live. The chat holds the transcript aside until the start succeeds and shows it once — a start that failed shows none of it, and a chat whose agent is started again drops the second copy. Anything else said during a start (its session, its options, its name, its status, its settling) belongs to that start and is taken at once (`Chat.isHistory`).

A reopened chat arrives as the same events a live one would — that is the point of the seam: pi's `get_messages` is translated by the pi adapter, ACP's `session/load` updates are replayed by the ACP one — so the live and the reopened chat can't drift apart. Each adapter gives its items ids of its own, from a fresh `run` per start, so an agent started again can't name an item an earlier one named.

The app's adapters are `ChatAgent.pi()` (pi's RPC mode) and `ChatAgent.acp(spec)` (an `ACPSpec`); the chat's side owns none of their differences. A chat's *title* never comes from the chat's own agent in either case: `title` runs a one-shot on the side prompts' agent (`PiOnce` — see [Side prompts](side-prompts.md)).

## The pi adapter: ChatPi.swift, Pi.swift

pi is the person's own — their providers, models and keys, which can come from their packages — but confined to the browser's tools. Behind `ChatAgent.pi` sits a smaller seam, `ChatPi` (`start`, `title` — again closures, so tests substitute a scripted pi), and a `PiProcess` speaking pi's RPC protocol.

### Finding and confining

- pi is found on the person's login PATH (`Pi.locate`), looked up once a run and cached; when it isn't found, the shell's cached environment is forgotten so the next look asks again — a pi installed since Search started is found without a restart. `Pi.executable` stands in for a fake pi in tests, run with Search's own environment and no login shell asked.
- It is started with `--mode rpc --session-dir <Chats/sessions>` — its sessions kept in Search's own folder, apart from the person's pi in a terminal — plus `Pi.confined(tools: AgentTools.names)`: `--tools browser_open,browser_tabs,…` with `--no-mcp --no-skills --no-prompt-templates --no-context-files --no-themes` (with no tools at all, `--no-tools` instead). None of pi's own tools (no shell, no files), none of the person's extensions' or MCP servers', no skills or project files that would tell it to use them.
- A new chat starts on the model chosen in Settings › AI (`chat.model`, else pi's own default); an earlier one keeps what its session used. The environment carries one extra variable: `SEARCH_CHAT: 1`.

### The extension and its two pipes

Search writes its extension `search-browser.mjs` beside the sessions each time pi starts (`AgentTools.extensionSource`), and starts pi with `--extension <that file> --system-prompt AgentTools.systemPrompt` — the browser's tools declared from the same catalogue (`AgentTools.tools`) that serves ACP's MCP server, so a tool can't be in one and missing from the other. A tool call travels over two more pipes on descriptors 3 (the extension to Search) and 4 (Search's answers) — descriptors only this process and pi hold, since nothing else Search has open goes to the child. A tool call never goes through a socket anyone else could reach. (ACP agents take the same tools over MCP instead — see [Browser tools and MCP](browser-tools-and-mcp.md); both routes end in `AgentTools.run`.)

`PiProcess` is the RPC client: commands out with ids `search-1`, `search-2`, …, and back on stdout `{"type": "response", "id": …}` lines resolve the waiting request. Lines that aren't responses are session events. An extension asking for a dialog through the RPC protocol (`extension_ui_request`, of kind select/confirm/input/editor) is answered as cancelled — no dialog is offered. On descriptor 3, `{"kind": "tool", …}` is a browser tool call (answered once on descriptor 4 with a `tool-result` line) and `{"kind": "cancel"}` is a call pi gave up on.

### What pi says, translated

`PiSays` (`.event`, `.tool`, `.cancel`, `.exit`) is turned into `AgentSays` by `PiAgent`, which is where pi's wire ends:

| pi's RPC event | AgentSays |
|---|---|
| `message_start` (role user / assistant) | `.user` (context taken off when drawn) / a new streaming message |
| `message_update` (`text_delta`, `thinking_delta`, `text_end`, `thinking_end`) | `.text` added to item `run-<message>-<index>`, or put whole and done |
| `message_end` (assistant) | `.done` for each streamed item, then the line it ends on |
| `tool_execution_start` / `tool_execution_end` | `.toolStarted` / `.toolEnded` (summary from `details.summary`, detail from the result's text) |
| `auto_retry_start` / `auto_retry_end` | `.status("Retrying…")` / `.status(nil)` |
| `session_info_changed` | `.named` |
| `agent_settled` | `.settled` |

The line an assistant message ends on (`PiAgent.ending`): a `stopReason` of `error` is an `.error` line with the message's `errorMessage`; `aborted` is the `.note` "Stopped." — and an `error` whose message says "aborted" is taken as the person's Stop, not a failure, since a request in flight that is aborted arrives as an error.

### Reopening, models, and the rest

- A start on a session file first asks `get_messages` and replays it as the same events a live turn would say (`PiAgent.replay`): user messages, text and thinking blocks whole and done, tool calls and their results, the ending line. The history is part of starting — a pi that can't give it is let go of and the start fails.
- The first `prompt` learns the session file from `get_state` and says it once as `.session`; `cancel` sends `abort`; `set` sends `set_model` (provider and id apart — pi wants them split) or `set_thinking_level`; `name` sends `set_session_name`.
- The menus are asked without waiting, as the chat does, so they fill in behind the first message: `get_available_models`, then `get_state` and `get_available_thinking_levels`. A thinking level is offered only for a model that reasons. Every ask is `try?`: one that didn't come leaves what was known in place, and a model pi uses that its list didn't name is added so the menu can name it.

## The ACP adapter: ACP.swift

Every agent that isn't pi is spoken to as an ACP *client*: JSON-RPC 2.0, one JSON object per line, over a `LineProcess`. `ACPConnection` is the wire (requests, notifications, the agent's requests back), `ACPAgent` is the adapter that turns ACP into `AgentSays`; ACP's wire never leaves that file.

The transport rule that makes the rest work: **every line is taken on the main thread, in order, responses included** — a `session/update` said before a response is heard before the request that response ends returns. Requests past their timeout fail as ones that didn't answer (`\(name) didn't answer <method>`); a request whose task is cancelled is given up on, the agent told nothing. Timeouts: `initialize` 30 s, a session 60 s, a start option 30 s, `authenticate` 300 s (a sign-in may wait on the person in a browser).

### initialize, session/new, session/load

`ACPAgent.start` gives the agent an empty folder of the chat's own — `Chats/Workspaces/<chat id>`, the same each time — because an agent keeps its sessions by folder, and an empty one gives its own tools nothing of the person's. If the spec has browser tools, an `MCPDoor` is opened first: a socket only this user can reach, with a token, whose `server` entry (`Search --mcp <socket> <token>`) goes to the agent as its stdio MCP server. Then:

1. `initialize` with `protocolVersion: 1`, `clientCapabilities` `fs` read/write `false` and `terminal` `false`, and `clientInfo` naming Search and its version. The answer's `agentCapabilities.loadSession` decides whether a saved chat can be reopened; its `authMethods` say how the person could sign in.
2. If a sign-in method was remembered and the agent still lists it, `authenticate` with it — one that no longer works is forgotten (`stale`), and the person is asked to sign in again.
3. `session/new` — `cwd` the workspace, `mcpServers` the door's one server (or none at all for a one-shot with `browserTools` false), plus the spec's `_meta` (agent-specific settings: Claude Code's own tools off, say). The answer's `sessionId` becomes the chat's session, said as `.session`.
4. A saved chat on an agent with `loadSession` is opened with `session/load` instead: the session id is known before its updates come, so they are taken for it. An agent without `loadSession` keeps its chats only while Search runs.
5. The spec's `startOptions` (Codex's read-only sandbox, say) are set with `session/set_config_option`, each only when this session listed that option id — every id the agent listed is kept for this, including categories Search never shows.

A `session/new` (or `authenticate`) that answers ACP's `auth_required` (-32000) becomes the chat's sign-in card (`AgentSignIn`), not an error line; the card offers the agent's own methods — one the agent runs itself, one run in a terminal, one that only needs a variable set. The environment the child gets is the login shell's, the spec's own on top, with the spec's `unsetEnvironment` removed after the merge: an inherited `CODEX_PATH` or `CLAUDE_CODE_EXECUTABLE` could otherwise run another binary than the one chosen.

### One prompt, and what each stopReason settles to

`session/prompt` carries the person's words as text. ACP agents don't say the person's message back while it is live, so the adapter says `.user` itself at once. The request's answer settles the chat by its `stopReason`:

| `stopReason` | The chat |
|---|---|
| `end_turn` | Finished — nothing more is said |
| `cancelled` | `.line(.note, "Stopped.")` |
| `refusal` | `.line(.error, "<name> refused to answer.")` |
| `max_tokens` | `.line(.error, "The answer ran out of room.")` |
| `max_turn_requests` | `.line(.error, "<name> took too many steps.")` |

and either way, `.settled` follows; a failed request ends the answer with its error and `.settled`. Stop is `session/cancel`, notified, and remembered (`cancelling`) so a permission request that arrives mid-cancel is answered cancelled.

`session/update` kinds are mapped to `AgentSays`: `user_message_chunk` buffers the person's message and says it as `.user` as soon as the agent says anything else; `agent_message_chunk` / `agent_thought_chunk` → `.text` streaming (same item while kind and `messageId` hold, else a new one, the last done); `tool_call` and `tool_call_update` → a step begun (or merged) and, with a status of `completed` or `failed`, ended; `config_option_update` → `.options`; `session_info_update` → `.named`. Everything else — `plan`, `available_commands_update`, `current_mode_update` — is ignored. Modes are how an agent's own tools are let back in, so they are never offered in the menus; only `model` and `thought_level` options are. An agent that answers the legacy `models` instead of `configOptions` gets a model menu driven by `session/set_model`.

### What may run: the permission rule

This is the security-critical part, stated precisely. A `session/request_permission` from the agent is **allowed — `allow_once` only** when:

- the call is **structurally identified** as one of `AgentTools.names` — Codex's shape, `rawInput.server == "search"` with a `rawInput.tool` that is one of them, marked `_meta.is_mcp_tool_call` (or, for an approval that names no tool, `_meta.is_mcp_tool_approval` for a step already known structural); or Claude Code's shape, `_meta.claudeCode.toolName == "mcp__search__" + name` — and, either way, **only from an adapter the spec trusts** (`ACPSpec.structuralTools`: `.codex`, `.claude`). Whatever kind the agent gave it: the kind is then the agent's label for a tool the catalogue asks the person about itself; or
- it is an **exact one** of `AgentTools.names` after at most one of the MCP server's prefixes (`mcp__search__`, `mcp.search.`, `search_`, `search/`, `search.`) — in the title, a tool name, a name, or Claude's meta — **and its kind runs nothing of the Mac's** (`other`, `read`, `fetch`, `search`, or none at all). A title that merely mentions a tool is the agent's own words, never enough; a request that leaves the kind out falls back to the kind the step was begun with, so leaving it out doesn't make a command harmless.

Anything else is refused: `reject_once`, then `reject_always`. The option Search answers with is the first the request offers of the kind it wants — and when the request offers no option of the kind it wants, whether because it means to allow and there is no `allow_once`, or because nothing matched and there is nothing to say no with — the request is answered `cancelled`. A one-shot (`browserTools` false) rejects before any browser-tool identity is considered; a run being cancelled answers `cancelled`.

The trust is narrow on purpose: an adapter not listed in `structuralTools` can never have its `rawInput` or `_meta` taken for one of Search's tools, and a step's structural identity is recomputed on anything that could identify or contradict it — a later update naming another server clears it.

### A step's line, matched back

A browser step's line ("Looked at 3 tabs") is Search's own answer to its MCP call, matched back to the step **by the tool's name and its arguments**: the adapter queues each answer's `details.summary` under a key of name plus the sorted-JSON arguments, FIFO, so two calls to one tool with different arguments keep their own lines even when their ends come out of order. Codex nests the tool's own arguments under `rawInput.arguments` when it names the server and tool; that shape is unwrapped, so the step ends on the catalogue's summary of the same call. A step whose line never came (a chat reopened) takes its line from `keptSteps`: the step lines kept per session in `Chats/Steps/<session>.json` (the session id with everything outside `[A-Za-z0-9_-]` replaced by `_`), read before `session/load`'s updates arrive and written whole after each live one. A non-browser step that failed with nothing to show says "Search gives \<agent> only the browser's tools."

Anything the agent asks that isn't `session/request_permission` — `fs/*`, `terminal/*`, anything unknown — is answered `method not found`: "Search doesn't offer <method>", code -32601, the same code an unset `onRequest` gives. ACP has no way to rename a session from the client, so `name` is a no-op on this adapter.

### One prompt over ACP

```mermaid
sequenceDiagram
    autonumber
    participant CH as Chat
    participant AG as ACPAgent the adapter
    participant CN as ACPConnection
    participant PR as the agent process
    CH->>AG: start(chat, session, hear)
    AG->>PR: spawn on a LineProcess in the chat's workspace
    AG->>PR: initialize — protocol 1, fs and terminal off
    PR-->>AG: agentCapabilities, authMethods
    AG->>PR: session/new — cwd the workspace, mcpServers the door
    PR-->>AG: sessionId, configOptions
    AG-->>CH: .session, .options
    CH->>AG: prompt(text)
    AG->>PR: session/prompt
    PR-->>CN: session/update — agent_message_chunk
    CN-->>AG: onNotification, main thread, in order
    AG-->>CH: .text, streaming
    PR->>CN: session/request_permission for a browser tool
    CN->>AG: onRequest
    AG->>CN: allow_once selected
    CN->>PR: outcome selected
    PR-->>CN: response with stopReason end_turn
    CN-->>AG: the response resolves the prompt
    AG-->>CH: .settled
```

One prompt over ACP, from the chat's `send` to its settling, with a permission request answered in the middle. Every arrow to `PR` is a JSON-RPC line on the child's stdin; every arrow back is a line of its stdout, taken on the main thread in order — a session/update sent before the prompt's response is heard first.

## The plumbing both run on

pi and every ACP agent are started the same way, by three small pieces none of the adapters owns.

### The login shell's environment (LoginShell.swift)

An app opened from the Dock doesn't get the shell's PATH, so pi — and the node it runs on — wouldn't be found without it. `LoginShell.environment` reads the person's login shell once (`$SHELL -l -i -c "printf '\0__SEARCH_ENV__\0'; /usr/bin/env -0"`, five seconds at most, the marker leaving out whatever a profile prints first), adds the usual install places to PATH (`~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin`, `~/.bun/bin`, `~/.npm-global/bin`), and caches the result. `forget()` drops the cache so the shell is asked again — that is how a program installed since Search started is found without a restart. Tests can substitute `environmentForTests` instead of touching the person's shell.

### A child process (ChildProcess.swift)

`ChildProcess.spawn` starts a program with stdin, stdout and stderr on pipes, and — when the caller asks for the bridge — two more pipes dup2'd to descriptors 3 and 4. Only those descriptors go with it (`POSIX_SPAWN_CLOEXEC_DEFAULT`): nothing else Search has open is inherited. And the child gets a process group of its own (`POSIX_SPAWN_SETPGROUP`), so a signal reaches whatever the program starts too, and nothing it leaves behind can hold its stdout open. `wait()` blocks until the program has exited *without reaping it first* — its pid, and its group, stay ours to signal until the reap — and reads the last 2000 characters of stderr for saying why it stopped, never parsed. Writes are flagged `F_SETNOSIGPIPE`, so a write to a program that has just gone fails instead of taking Search down.

### A line at a time (LineProcess.swift)

`LineProcess` is the frame pi's RPC and ACP's JSON-RPC share: a program talked to one line of JSON at a time over its stdin and stdout.

- Lines are split on **LF alone** — Swift's character-class newline splitting would treat U+2028 and U+2029, which JSON strings may hold, as line breaks and cut a record in two; matching the LF byte only never does. A trailing CR is dropped.
- Each line is parsed off the main thread and handed to the adapter in order; each adapter hops to the main actor — ACP for every line, responses included; pi for events and tool calls.
- Writes go out one at a time on a serial queue of their own, so a program that has stopped reading — a full pipe — waits there and never holds the caller.

### Letting one go

One agent process per chat, stopped when the chat closes or the agent is let go of (`Chat.close`, `AgentLink.stop`):

1. **stdin closed** — the orderly shutdown a line protocol understands;
2. then, after a grace (three seconds by default), **SIGTERM**;
3. and two seconds after that, **SIGKILL** — each to the **process group**, so even a program that ignores the first, or a child it left behind, still goes.

Two subtleties: stdout closing means the program is done *talking*, not that it has gone — one that closed it and stayed is signalled the same way, a few seconds later — and a connection dropped before its program ended still reaps it, so no zombie is left.

## Lifecycle in one place

A chat holds one `AgentLink` at a time; a start in flight is shared, not duplicated (a second `ready()` awaits the first). The link is let go of through `Chat.close` — when the chat is closed or deleted, when its agent is switched before it has begun anything, or when it signs in again — and a start that lands after the chat moved on stops its own link. `.exit` — which may arrive before `start` returns — fails everything still waiting, ends the door if there is one, and is said once; the chat settles, with an error line only if it was busy. A tool call to a chat that has let its agent go is answered "Stopped." rather than left hanging, on both adapters.

## Tests

The seam is what makes the chat testable without a provider; see [Test suites](../testing/test-suites.md) for the place of these in the run.

- **ScriptedPi** (`Tests/SearchTests/ScriptedPi.swift`) — the scripted agent *behind the pi adapter* (`ChatAgent.pi(script.pi)`), so the chat and the adapter are tested together: a test says what pi answers, emits the events a real one would (from **PiTranscripts** — pi's recorded lines, 1.2.0, RPC mode, with Search's flags and extension), calls the browser's tools, stops it or kills it. The chat's lines, status, asks and titles are checked without a provider.
- **ACPTests** — the wire itself against `Tests/fixtures/scripted-acp-agent.py`: a Python script speaking ACP from a scenario file, logging every message it receives. No provider, no tokens: initialize's handshake, updates heard before the response that ends them, permission requests answered and unknown methods refused, errors with their `data` detail, an agent that ends while a prompt waits.
- **ACPChatTests** — the same script behind a real `Chat` through `ChatAgent.acp`: streaming and settling, tools over MCP with their summaries, permissions refused and allowed (including Codex's structural shape, an untrusted adapter's same shape refused, identity lost when a later update names another server), Stop, reopening with kept step lines, config options and legacy models, start options set before the first prompt, a start that hangs giving up, each chat in its own folder.
- **ACPLiveTests** — real agents, only when `SEARCH_LIVE_ACP` (or `SEARCH_LIVE_ACP_AGENT`) is set, since they spend the person's tokens. The wire is recorded through `ACPConnection.recorder` to a transcript to replay later.
- **LineProcessTests / LoginShellTests / PiTests** — the plumbing: writes that never block on a full pipe, dropped processes reaped, the shell's cache forgotten and asked again, pi confined to its flags.

## See also

- [Agents and adapters](agents-and-adapters.md) — which agents exist, how they're found on the login PATH, and the pinned ACP adapters for Claude Code and Codex
- [Browser tools and MCP](browser-tools-and-mcp.md) — the tool catalogue both wires deliver, `AgentTools.run`, and the MCP door and server
<!-- openwiki: broken internal link [sidebar-chat.md] file "sidebar-chat.md" does not exist. Fix the href or restore the target, then delete this comment. -->
- [Sidebar chat](sidebar-chat.md) — the chat that owns every rule this page deliberately doesn't
- [Side prompts](side-prompts.md) — the one-shot runs that name chats and suggest, over the same seam with no browser tools
- [Test suites](../testing/test-suites.md)
