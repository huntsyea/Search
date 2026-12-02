---
type: feature subsystem
title: "Agents, ACP adapters and sign-in"
description: Which agents a chat can run on and how each is found, confined and signed in — the known-agents table with each agent's launch line and own-tools policy, discovery against the login shell's PATH, custom agents, the pinned ACP adapters Search installs for Claude Code and Codex, the sign-in cards, and the agent and model settings in Settings › AI.
tags: [ai, agents, acp, adapters, sign-in, discovery, login-shell, settings, security, npm]
verified:
  - by: openwiki/0.7.2
    at: 2026-12-02T05:11:14.180Z
sources:
  - id: openwiki-source-d5aa4c23d7f55f5b32fc1e03
    resource: repo://Sources/Search/ACP.swift
  - id: openwiki-source-8854a5f93a17814701f5e39c
    resource: repo://Sources/Search/Adapters.swift
  - id: openwiki-source-a9f3c9c6c30aeb46de89393c
    resource: repo://Sources/Search/AgentOnce.swift
  - id: openwiki-source-f4318cd91e4535506af319a7
    resource: repo://Sources/Search/Agents.swift
  - id: openwiki-source-324063ee0bdd897d5e30dd26
    resource: repo://Sources/Search/ChatPanel.swift
  - id: openwiki-source-bc5fc1eedc4246886cb78fc6
    resource: repo://Sources/Search/Chats.swift
  - id: openwiki-source-f53d026d3fc64ecd6ea286f0
    resource: repo://Sources/Search/LoginShell.swift
  - id: openwiki-source-fc9b78c55ddd3ec773fb0af8
    resource: repo://Sources/Search/Prefs.swift
  - id: openwiki-source-84006d5d987b894a14994de8
    resource: repo://Sources/Search/Settings.swift
  - id: openwiki-source-ef9dd5a8a0cc2b67a0bf2b27
    resource: repo://Tests/SearchTests/AdaptersTests.swift
  - id: openwiki-source-e44ce9042c9a4679ab4ae07e
    resource: repo://Tests/SearchTests/AgentsTests.swift
  - id: openwiki-source-e32b2b4baff354339fe2f2fe
    resource: repo://Tests/SearchTests/SignInTests.swift
generated: { by: "openwiki/0.7.2", at: "2026-12-02T05:11:14.180Z" }
---

# Agents, ACP adapters and sign-in

<!-- openwiki: broken internal link [sidebar-chat.md] file "sidebar-chat.md" does not exist. Fix the href or restore the target, then delete this comment. -->
A chat in the sidebar runs on one *agent* — a coding agent program on the person's Mac: pi, or an ACP agent spoken to over the Agent Client Protocol. Which agents exist, how each is found, confined and signed in is `Agents.swift`'s and `Adapters.swift`'s; the wire an agent is spoken over — `initialize`, `session/new`, the permission rule — is [Chat wires](agent-wires.md), and the chat's own rules are [Sidebar panel and chat](sidebar-chat.md). The decisions behind all of it are in [docs/design/agents.md](../../docs/design/agents.md), and the words used here are [GLOSSARY.md](../../GLOSSARY.md)'s.

Every agent Search starts is *confined*: it gets only the browser's tools ([Browser tools and MCP](browser-tools-and-mcp.md)) and none of its *own tools* — a shell, files, the web. Never Search's to give, the policy is stated per agent in two ways, and Settings says which:

- **Switched off** (`OwnTools.off`) — the agent's own settings turn them off where it allows: pi's flags (`Pi.confined`), Claude Code's meta options, opencode's permission config.
- **Refused** (`OwnTools.refused`) — it can't be told to drop them: Search refuses every permission request it asks for (the rule is [Chat wires](agent-wires.md)'s to state precisely), and it runs in an empty folder of the chat's own, where its own tools have nothing of the person's to touch.

*Signed in* is the agent's own business, never kept by Search: the sign-in happens in the agent, and Search only remembers *how* it was done.

## The known table (Agents.known)

`Agents.known` is the table of agents Search knows how to start, in the order the picker offers them. Every one was checked to start over ACP against a real `initialize` on 15 Oct 2026; Claude Code and Codex don't speak ACP themselves, so an ACP adapter carries each. pi is not in the table — it is always offered, whether or not it is installed, so a chat on pi can say so.

| Agent | id | Launched as | Own tools | Sign-in command |
|---|---|---|---|---|
| Claude Code | `claude` | `node` running the pinned adapter | off — `_meta.claudeCode.options`: `tools` `[]`, `settingSources` `[]`, `strictMcpConfig` true | `claude` |
| Codex | `codex` | `node` running the pinned adapter | refused — read-only start option, shell off in Search's own config | `codex login` |
| opencode | `opencode` | `opencode acp` | off — `OPENCODE_PERMISSION` denies all but `search_*` | `opencode auth login` |
| Oh My Pi | `omp` | `omp --no-tools --no-extensions --no-skills --no-rules acp` | refused, empty folder | — |
| Grok | `grok` | `grok agent --no-leader stdio` | refused, empty folder | `grok login` |
| Hermes | `hermes` | `hermes acp` | refused, empty folder | `hermes setup` |
| Gemini | `gemini` | `gemini --acp` | refused, empty folder | `gemini` |
| Cursor | `cursor` | `cursor-agent acp` | refused, empty folder | `cursor-agent login` |
| Kimi | `kimi` | `kimi acp` | refused, empty folder | `kimi login` |

opencode's environment carries four variables: `OPENCODE_CLIENT=acp`, `OPENCODE_ENABLE_QUESTION_TOOL=false`, `OPENCODE_DISABLE_CLAUDE_CODE=1`, and the permission config that switches its own tools off.

One flag of its own: Cursor's `modelIsTheAgentsOwn` — cursor-agent keeps a model chosen over ACP as its own default, so Search never chooses one for it and never remembers one for its next chat ([models](#models-each-agent-keeps) below).

## Finding them: one look per run

`Agents.shared` is the singleton that owns the list. Its `init` starts one look, and the list it produces is what every menu offers:

- **Off the main thread** — `look()` bumps a `generation` counter and runs `Agents.found()` on a detached task; the answer lands on the main actor only if its generation is still the newest, so a look that started before a `refresh()` can't put its older answer over the newer one.
- **The custom tail is read when the look lands**, not in the snapshot: an agent added or removed while the look was away still stands.
- `looked` says the first look has finished; `ready()` suspends until it has — what a saved chat's agent needs before it can tell whether it is still here.
- `visible` is `all` minus the ones the person hid — what the chat's picker and Settings' pickers offer. Hiding is kept under `chat.agents.hidden`, and **pi is never hidden**.

What a look finds, in order: pi first (always), then each known agent found, in the table's order, then the person's own custom agents.

- A known agent that speaks ACP itself is found when its program is on the PATH — a program name containing `/` used as written, anything else looked up as the first executable of that name on the login shell's PATH (`Agents.firstExecutable` → `LoginShell.find`).
- Claude Code and Codex are found only when **both** the person's own CLI — whose sign-in the adapter uses — **and `node`** are on the PATH. Node is what runs; the adapter's script is its only argument; the CLI is kept separately as `cliPath`, for terminal sign-in. The look also fixes what the adapter is trusted to identify structurally (`structuralTools`: `.claude`, `.codex`) and the variables each must lose (`CLAUDE_CODE_EXECUTABLE`, `CODEX_PATH`) — an inherited one could run another binary than the one chosen.
- A known agent that isn't on the PATH isn't offered at all.

### The login shell's environment (LoginShell.swift)

An app opened from the Dock doesn't get the shell's PATH, so nothing installed with npm, Homebrew or bun would be found without it. `LoginShell.environment` runs the person's login shell once — `$SHELL -l -i -c "printf '\0__SEARCH_ENV__\0'; /usr/bin/env -0"`, the marker leaving out whatever a profile prints first — with **five seconds at most**, falling back to Search's own environment when the shell can't be read. The usual install places are added to PATH when the shell's missed them (`~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin`, `~/.bun/bin`, `~/.npm-global/bin`), and the result is cached for the run. `forget()` drops the cache so the shell is asked again — that is how a program installed since Search started is found without a restart.

`Agents.refresh()` does exactly that, then looks again: `LoginShell.forget()`, the agents' remembered model lists dropped too (`AgentOnce.forgetModels()` — a newer agent may list other models), and a fresh look. Settings' **Refresh** button is the one that calls it, and `add`/`remove` drop the model lists for the same reason.

## A chat's agent

Each chat runs on the one it was started with, kept with the chat in `chats.json` (`agent` and `agentName`, beside id, title, session, updated and mode). Three moments matter:

- **A new chat** starts on the agent chosen in Settings › AI (`chat.agent`, pi unless changed) — the choice is taken even before the first look has finished, since whether it is hidden needs only the settings. The footer's picker can change it until the chat has begun (a message sent, an item drawn, or the chat listed at all); after that it is fixed, and the chat list shows each chat's agent beside its title.
- **The start** is when the agent is really looked up, not when the chat is made. `Agents.chatAgent(id)` returns a wrapper whose `start` first waits for `ready()` — the first look may still be in flight when a saved chat is opened at startup — and only then calls an agent gone: one that isn't there any more fails with "`<name>` isn't on this Mac any more.", the name kept with the chat when there is one.
- **A chat that has exchanged nothing falls back to pi**: a brand-new chat with no session and no items whose agent isn't found starts on pi instead, so nobody is left with a chat that can't say anything. A chat that has begun keeps its agent and says it is gone.

```mermaid
sequenceDiagram
    autonumber
    participant CH as Chat
    participant AG as Agents
    participant AD as Adapters
    participant WI as ACPAgent over the wire
    participant PR as the agent program
    CH->>AG: start on the chat's agent id
    AG->>AG: ready, wait for the first look to land
    AG->>AG: choice(id), its spec
    AG->>AD: isSetUp(adapter)
    alt the adapter is not there yet
        AD-->>CH: AgentNeedsSetUp, the Set Up card
    else it is set up
        AG->>WI: prepared spec, the remembered sign-in
        WI->>PR: initialize
        PR-->>WI: authMethods
        WI->>PR: session/new
        alt auth_required
            WI-->>CH: AgentSignIn, the sign-in card
        else a session opened
            PR-->>WI: sessionId, configOptions
            WI-->>AG: state ready, remember the method that worked
            AG-->>CH: the link, the chat runs
        end
    end
```

One start of a chat on an ACP agent: the look is awaited, the adapter checked, Codex's home prepared, the remembered sign-in tried, and each of the three things that can stop a start — an adapter to set up, a sign-in to do, an agent that is gone — surfaces as a card or a line rather than a silent failure.

## Claude Code and Codex: ACP adapters

The two agents that don't speak ACP themselves are carried by Zed's adapters, installed by Search at a pinned version — `@agentclientprotocol/claude-agent-acp` 0.91.0 and `@agentclientprotocol/codex-acp` 2.2.2 (`Adapters.claude`, `Adapters.codex`) — so one code path serves every agent. No `npx` at launch: the package is installed into Search's own folder the first time that agent is chosen, then run with the person's own node.

- **Where**: `Store.folder/Agents/<agent>-<version>`, so a new pinned version sits beside the old. Its program is `<folder>/node_modules/<package>/dist/index.js`.
- **Whether it is set up** (`isSetUp`) needs both the entry script and the package's own `package.json` **naming exactly the pinned version** — a half-finished install is not a set-up. Until then a chat on that agent starts by failing with `AgentNeedsSetUp`, and the chat shows a **Set Up** card over its box (Settings' row offers the same button).

### The install

`Adapters.setUp` is one install at a time per adapter: a second caller awaits the task already running rather than starting its own. The install itself:

- **npm from the login PATH** — `LoginShell.find("npm")` — with the login shell's environment, so the person's own npm does the work. With none there, the install fails with "Setting up `<agent>` needs npm — install Node.js, then try again."
- **`--ignore-scripts`**, so none of the package's own scripts run: nothing of the package runs until the agent is started. Also `--no-audit --no-fund --omit=dev --loglevel=error`, exactly `<package>@<version>`.
- **Into a staging folder** beside the final one (`<final>.partial-<uuid>`), **five minutes at most** (`finish(deadline: 300, requireSuccess: true)`, off the main thread), and the old set-up folder goes only for one whole enough to replace it: the entry script present and the `package.json` naming the pinned version — npm can exit well with nothing installed, or with a part of it.
- **Any failure** — npm's own words when it fails, the timeout, a package that didn't land whole — removes the staging folder and leaves the final folder exactly as it was.

```mermaid
flowchart TD
    A["Set Up pressed"] --> B["npm found on the login PATH"]
    B -->|"not there"| F["fails, install Node.js and try again"]
    B --> C["npm install into a staging folder beside the final one"]
    C --> D["ignore-scripts, exactly the pinned version, no dev packages"]
    D --> E["five minutes at most, off the main thread"]
    E -->|"exited badly or landed in part"| G["staging removed, the final folder untouched"]
    E -->|"landed"| H{"package.json names the pinned version"}
    H -->|"no"| G
    H -->|"yes"| I["staging moved into place of the final folder"]
```

The install as one swap: nothing is trusted until it landed whole, and a failed install changes nothing.

The card's **Set Up** runs it from the chat too (`Chat.setUpAdapter`): the box says "Setting up `<agent>`…", and what the card interrupted — the message, the open, the option — is retried once it lands. A guard on the chat's `life` keeps an install that finishes after the chat was closed, deleted or switched from retrying into a chat that moved on; a failure there is an error line.

### Claude Code's own tools off

Claude Code takes its settings in `session/new`'s `_meta`, built at the look: `Adapters.claudeMeta` carries Search's system prompt and `claudeCode.options` — `tools: []`, `settingSources: []`, `strictMcpConfig: true` — so none of the person's settings, hooks, plugins or MCP servers come with it, only Search's MCP server. Its adapter is trusted to identify Search's tools structurally (`structuralTools: .claude`), and `CLAUDE_CODE_EXECUTABLE` is unset: the adapter would run another Claude binary given one.

### Codex's own home

Codex reads its settings only from its home's file, not from the environment, so Search gives it a home of its own — `Store.folder/Agents/codex-home` — prepared **fresh at each start** (`Agents.prepared`), so a home that can't be made or linked stops that start rather than the look that made the spec. Three things go in it:

- **`config.toml`, written by Search** ("changes are lost"): `sandbox_mode = "read-only"`, `approval_policy = "on-request"`, `web_search = "disabled"`, and a `[features]` table with its shell, unified exec, apps, browser and computer use, multi-agent, plugins, hooks and the rest all off. **Code mode stays on**: this Codex's models call every tool — Search's MCP tools included — through code mode's `exec`, a JavaScript runtime that calls tools rather than a shell, so with it off Search's tools couldn't be reached at all. With the shell off but code mode, `apply_patch` and a few others remaining, its own tools are **refused**, not switched off; the start option `mode: read-only` is set as each session starts, and `CODEX_CONFIG` is replaced with `{}` in the child's environment so an inherited config can't switch them back on.
- **`auth.json`, a symlink to the person's own** — `CODEX_HOME` from the login environment when it is set, `~/.codex` otherwise — so their sign-in is used and one done here is theirs too. The link is reconciled at every start: a link to the right file is kept, a link anywhere else is replaced, and a regular file (a sign-in made here, or one Codex wrote in place of the link) becomes the person's when they have none, or goes when they have one.
- **`CODEX_HOME`** pointed at it in the child's environment, and **`CODEX_PATH` unset** after the merge — an inherited one could run another binary.

## Sign-in

Sign-in is never probed ahead: Search never asks an agent whether it is signed in. Instead, `initialize`'s answer carries `authMethods` — read for two purposes, to sign in again with the method the person used before, and to say how when the agent asks — and a start the chat already asked for (its message, its saved history, its model menu) that answers ACP's `auth_required` (-32000) becomes the chat's **sign-in card** (`AgentSignIn`), not an error line.

A method is one of three kinds, as the agent lists it (`AgentSignIn.methods`):

- **one the agent runs itself** — the card shows a button for it; pressing it rebuilds the chat's agent with that method and starts again, so `authenticate` is asked inside the start (`Chat.signIn(with:)`). Its `description`, when it has one, is the button's tip.
- **a terminal command** — the agent's own launch line (the program it is started with, and its arguments) plus the method's own arguments; **Open in Terminal** runs it. A method may also name variables (`env`, an object or a list of `{name, value}` pairs) that are exported ahead of the command.
- **no terminal method at all** — the table's login command stands in, rewritten to the agent's own program: for Claude Code and Codex that is the **CLI** found on the PATH (`cliPath`), not the adapter's node — `claude`, `codex login`.

### The card

The card sits over the chat's box (as the ask card does): "`<agent>` needs you to sign in.", the agent's methods as buttons, **Open in Terminal** for a terminal method (its command and its variables) or, when there is none, the agent's own login command from the table, **Try Again**, and **Not Now**. What the sign-in interrupted is kept — the message sent, the saved history being opened, the option chosen, the menu's quiet start — and **sending is refused while the card is up**, so the message kept for Try Again is the one that goes, and only once the agent takes it. Try Again does the kept thing again (having signed in a terminal, it is the way back); Not Now drops card and kept thing together.

Terminal sign-in is written as a **`.command` file** in the temp folder — `Search sign-in – <agent>.command`, mode 0700 — and opened, so Terminal runs it: `#!/bin/zsh -l`, the variables the method needs exported first, then the command, every word and value single-quoted with a quote inside escaped as `'\''`, and a last line telling the person to go back to Search and press Try Again.

### What is remembered

A method that worked is remembered per agent, under `chat.agents.signin.<id>`, and put in the next chat's spec: after `initialize`, if the agent still lists it, `authenticate` is asked with it inside the start, so the session opens without a card. Two rules keep that honest:

- The method is remembered **only once a start that used it worked** — not when the person presses the button.
- A remembered method the agent **rejects** comes back as a card marked `stale`, and is forgotten at once, so it can't trap the next start too.

Each start of a chat's agent also notes what it came to, under `chat.agents.state.<id>`: ready, sign-in wanted, or nothing yet. Settings reads that (`Agents.state`) and says per agent "Signed in", "Needs you to sign in", or nothing at all.

## Custom agents

Settings' **Add Agent…** asks for a name and a command line; the agent is then run as an ACP agent under the same rules as any other — its own tools refused, in an empty folder, only the browser's tools given.

- The line is split like a shell's words (`Agents.words`): whitespace separates, single and double quotes group, a backslash keeps the character after it — except inside single quotes, where a backslash is just a character. A line a shell couldn't run is refused with why: an **unclosed quote**, **no program**, or a **relative path** (only a full path, a `~/` path, or a name on the PATH — a relative path would mean something else run from the chat's own folder).
- A blank name takes the program's; the agent is kept under `chat.agents.custom` as `{id, name, command}` with an id of `custom.<uuid>`, appended after the known ones, and read back by the next look. **Remove** (Settings' row) takes a custom one away; known agents and pi are not removed.
- Where the program is, as the look reads it: a `~/` path is the home made full, a full path used as written, a bare name found on the PATH — a bare name not found, and a relative path, leave the agent listed but without a spec, and Settings' row says "Not found".

## Settings › AI

Settings' AI page (the case is still `.chat`, as Settings remembers it) is where every agent choice lives. The AI add-on has a page of its own (case `.ai`, `AISettings`) that shows only when the add-on is shipped — see [AI add-on](assistant.md); this one is always there.

Top to bottom (`ChatSettings`):

- **Sidebar panel** — the switch for the column the chat lives in (⌥⌘B).
- **Agent for new chats** — a menu of the agents found and not hidden (`chat.agent`, pi unless changed).
- **The agents card** (below).
- **Agent for suggestions, titles and Sort Tabs** — the side prompts' agent (`chat.side.agent`, pi unless changed), with its model beside it. Choosing another agent clears the model kept for the last, which its menu wouldn't list. When the side agent is pi, the page shows pi's models for the side prompts and the model new chats start on; when it is another agent, its models are asked for live and the page says what came of it: the menu once they are listed, "Set up `<name>` first" with a **Set Up** pill when its adapter isn't there, "`<name>` needs you to sign in — open a chat with it to sign in", or the failure with **Try Again**. When that agent keeps every one-shot in its own list of sessions — every ACP agent but Claude Code (whose one-shot sessions are suppressed) and Codex (whose are in Search's own home) — the page says so.
- **Suggest things to do with the page** — the suggestions switch (`chat.suggests`).
- **Sites the chat acts on without asking** — the sites answered "Always", each with **Forget**, and **Forget All** (the `agent.site.<domain>` grants).
- **Sort tabs** — the switch (`tabs.sort`), with pi's model for sorting when the side agent is pi; otherwise the side agent's one model does the sorting.

The side prompts themselves — the pills over the chat's box, a chat's title, Sort Tabs — are [Side prompts](side-prompts.md)'s; each is one question asked of this agent with no tools at all.

### The agents card

One row per agent in `all` — hidden ones included, since the row is where they are hidden. Each row says under the name: where the program is (the CLI for an adapter-carrying agent), what happens to its own tools ("Its own tools are switched off", or "Its own tools are refused when it asks, and it runs in an empty folder"), its adapter when it has one ("ACP adapter 0.91.0" or "Needs its ACP adapter"), how its last start went ("Signed in", "Needs you to sign in", nothing when it has never started), and what a failed Set Up said. At the row's right: **Set Up** (or "Setting up…") while an adapter is missing, **Remove** for a custom one, and the visibility switch for everything but pi. Under the rows: **Refresh** (disabled, "Looking…", until the first look has landed) and **Add Agent…**; a line beneath says where agents are found and that an added one runs as an ACP agent.

## Models each agent keeps

An agent's last chosen model is remembered per agent, under `chat.agents.model.<id>`, and a new chat on that agent starts on it — set inside the start, before the first message is sent, and only when the session lists it. The chat's model menu is what chooses it (`Chat.choose`), and the model pi uses still comes from Settings, so only the others are kept.

The exception is the agent that keeps a model chosen over ACP as its own default — cursor-agent. For it Search neither chooses nor remembers: a new chat takes its own default, the menu says "Also changes Cursor's own default", and `Agents.modelIsTheAgentsOwn` guards every place a model would be set or kept.

## The one-shot agent

`Agents.oneShotAgent(id)` builds the agent the side prompts ask: started as a chat's would be — the same sign-in, the same adapter check, the same settings — but with **no browser tools** (`browserTools` false, so `session/new` is given no MCP server at all and the run has no tools), and for Claude Code with **`persistSession` false**, so nothing of the run is left in the person's own history. It runs in **one fixed empty folder** of its own under `Chats/Workspaces` — a UUID no chat ever uses — and one question is asked before it is stopped. The run itself, its sixty-second deadline and its model handling are [Side prompts](side-prompts.md)'s; Settings' model menu for the side agent asks the same one-shot for the agent's models, keeping the answer only while the agents don't change.

## Tests

All in `Tests/SearchTests/`, each in a test world with a PATH of its own standing in for the person's login shell's, so what is found doesn't depend on this Mac.

- **AgentsTests** — the look: pi first, the known ones found on the PATH in the table's order, one that isn't there not offered; hiding (and pi never hidden); custom agents end to end, the command-line rules (`words` parsing, the three refusals, `customPath`), the terminal sign-in command and the `.command` text; a chat keeps its agent, a listed chat can't switch, a brand-new chat whose agent is gone falls back to pi, and what was added or removed while a look was away stands when it lands.
- **AdaptersTests** — a fake npm (a shell script that writes the package and `package.json` it was told to install) and a fake PATH: the pinned adapter installed exactly (`--ignore-scripts`, the staging folder beside the final one moved in whole), npm's own words on failure, a half-finished install not set up and nothing left behind, two callers waiting on one install; Claude and Codex found through their adapters (node as the path, the script as its argument, the CLI as `cliPath`, the structural trust, the unset variables, Claude's options, Codex's config and home and its auth link reconciled every way), a terminal sign-in running the CLI, a Codex home that can't be made stopping the start; a chat on Claude Code asking for Set Up before anything is sent, a pending send winning over the menu's quiet start, and an install finishing after its chat was deleted retrying into nothing.
- **SignInTests** — a scripted ACP agent added as a custom one, so the whole way through Agents is exercised: a chat made before the first look still reaches its agent; the card asked, the state noted, the message kept; signing in sends the message (`authenticate` before the `session/new` that opened); the method remembered for the next chat, a rejected one forgotten and asked again; terminal methods carrying the agent's own launch line plus the method's args; a model remembered for the next chat; a start for the menu alone not counting as begun; a send waiting on the card, an open retried by Try Again.
- **AgentOnceTests** — the one-shot: no tools at all (`mcpServers` empty, an MCP step that can't run), nothing approved, the system prompt ahead of the words, the model set first only when the agent lists it, the deadline ending a hung start, the agent stopped, the models listed without a prompt, one start shared by concurrent asks, set-up and sign-in reported for Settings' menu, and a request for pi never reaching another agent.

## See also

- [Chat wires](agent-wires.md) — the seam a chat talks to its agent over, pi's RPC mode and ACP's JSON-RPC, the permission rule that refuses an agent's own tools, and the process plumbing
- [Browser tools and MCP](browser-tools-and-mcp.md) — the catalogue of browser tools every agent is given, and the MCP door that carries them
<!-- openwiki: broken internal link [sidebar-chat.md] file "sidebar-chat.md" does not exist. Fix the href or restore the target, then delete this comment. -->
- [Sidebar panel and chat](sidebar-chat.md) — the chat that owns every rule this page leaves alone: busy and settled, asks before acts, pause, marks, gather
- [Side prompts](side-prompts.md) — the one-shot runs the side agent is asked, away from any chat
- [AI add-on](assistant.md) — the other AI in Settings, an add-on of its own held back by `AI.shipped`
- [Persistence and the Store](../architecture/persistence.md) — where `Store.folder` is, and how test worlds are kept apart from the browser somebody is using
- [Test suites](../testing/test-suites.md) — where these tests sit in the run
