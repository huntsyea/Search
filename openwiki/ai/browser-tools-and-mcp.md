---
type: feature subsystem
title: "Browser tools for agents, and the MCP server"
description: The twelve browser tools a chat's agent is given — declared once in AgentTools with their reads, shows and acts kinds — the ask-before-acting pipeline every call runs through, and how ACP agents reach them over an MCP server on a per-chat Unix socket, bridged by the Search binary in its --mcp helper mode.
tags: [ai, agents, browser-tools, mcp, json-rpc, unix-socket, permissions, security]
verified:
  - by: openwiki/0.7.2
    at: 2026-12-02T05:11:14.180Z
sources:
  - id: openwiki-source-d5aa4c23d7f55f5b32fc1e03
    resource: repo://Sources/Search/ACP.swift
  - id: openwiki-source-926bbe61711a3179c70f8dbd
    resource: repo://Sources/Search/AgentTools.swift
  - id: openwiki-source-45430fe9b869897e3e603611
    resource: repo://Sources/Search/AIPage.swift
  - id: openwiki-source-5e71079e43cffa950de2129a
    resource: repo://Sources/Search/ChatPi.swift
  - id: openwiki-source-bc5fc1eedc4246886cb78fc6
    resource: repo://Sources/Search/Chats.swift
  - id: openwiki-source-c346babaa691afab240952e0
    resource: repo://Sources/Search/ChildProcess.swift
  - id: openwiki-source-4b3cc120b69529de4392d5eb
    resource: repo://Sources/Search/Main.swift
  - id: openwiki-source-ec36ba95e22e5cb2e4005bdc
    resource: repo://Sources/Search/MCP.swift
  - id: openwiki-source-0a85cdb89a4ba1d1a9ba09e3
    resource: repo://Sources/Search/Pi.swift
  - id: openwiki-source-6e6b2e557229ef129b26e320
    resource: repo://Sources/Search/Tab.swift
  - id: openwiki-source-0b430acabb53f3cc460bc809
    resource: repo://Sources/Search/UnixSocket.swift
  - id: openwiki-source-747ece0745dc98dfe6f66201
    resource: repo://Tests/fixtures/scripted-acp-agent.py
  - id: openwiki-source-49df7104ed7745fbde65f368
    resource: repo://Tests/SearchTests/ACPChatTests.swift
  - id: openwiki-source-793b6a44d3e5a994c8472c5e
    resource: repo://Tests/SearchTests/AgentToolsActingTests.swift
  - id: openwiki-source-273e2f55f40637252a28abd4
    resource: repo://Tests/SearchTests/AgentToolsTests.swift
  - id: openwiki-source-1bd0c0af0ffcb61525e1ef45
    resource: repo://Tests/SearchTests/LocalDownloadServer.swift
  - id: openwiki-source-83d364b16e5215b9d8a9ee35
    resource: repo://Tests/SearchTests/MCPTests.swift
generated: { by: "openwiki/0.7.2", at: "2026-12-02T05:11:14.180Z" }
---

# Browser tools for agents, and the MCP server

A chat in the sidebar gives its agent eyes and hands in the browser: the agent can list the tabs, read a page, take a picture of one, and — with the person's leave — click, type, open and close. All of that is twelve tools declared once in `AgentTools.tools` (`Sources/Search/AgentTools.swift`), and every call to one of them, from either of the two routes an agent takes, ends in the same place, `AgentTools.run`, so the rules that matter — asking before an act, pausing, marking the tab, gathering a tab the agent opened into the chat's group — stay in one place rather than being re-implemented per wire.

The two routes are deliberately different in shape and identical in effect:

- **pi** gets the tools as a small extension Search writes beside its sessions (`AgentTools.extensionSource`): each tool there only forwards its call over the pipes on descriptors 3 and 4 that only this process and pi hold.
- **Every ACP agent** gets them as an **MCP server** — the one transport every ACP agent must accept — spoken over a Unix socket of the chat's own, reached through the Search binary itself started in a `--mcp` helper mode that is nothing but a byte pipe.

<!-- openwiki: broken internal link [sidebar-chat.md] file "sidebar-chat.md" does not exist. Fix the href or restore the target, then delete this comment. -->
The words used here are [GLOSSARY.md](../../GLOSSARY.md)'s: a browser *tool*, the *catalogue*, a tool's *kind*, an *act*, the *ask* put to the person, the *mark* on a tab, *gathering* a tab into the chat's group. How a chat talks to its agent at all is [Chat wires](agent-wires.md); the chat's own rules and the panel are [Sidebar panel and chat](sidebar-chat.md); the design decisions are in [docs/design/agents.md](../../docs/design/agents.md) ("The browser tools over MCP").

## The catalogue: twelve tools, declared once

Each tool is a `BrowserTool`: its name, the short title pi shows ("Read page"), its description for the model, its parameters as plain JSON Schema properties (each `string` or `boolean`, each with words of its own), the *step line* the chat shows while the call runs ("Clicking"), and its body — what it does when called. The body's case is the tool's *kind*:

| Kind | What it does | So the catalogue |
|---|---|---|
| `reads` | Looks, and changes nothing | Answers at once; asks nothing, marks nothing |
| `shows` | Changes only what the person sees — the tab in front, how far a page is scrolled | Answers at once; asks nothing, marks nothing |
| `acts` | Changes a page or the tabs | Plans the act, and the catalogue does the rest: asks first, marks the tab |

The twelve, in the order every agent is told them:

| Tool | Kind | Takes | Does |
|---|---|---|---|
| `browser_tabs` | reads | — | Lists the window's tabs: id, title, address, which is in front, private/pinned/asleep |
| `browser_read` | reads | `tab`? | Reads a tab's visible text (the article when there is one), fenced as the website's words |
| `browser_screenshot` | reads | `tab`? | A JPEG picture of the tab as it appears now |
| `browser_find` | reads | `tab`?, `query`? | The page's links, buttons and fields, each with a reference `e1, e2…` for the acting tools |
| `browser_open` | acts | `url`!, `background`? | Opens an address in a new tab; returns its id |
| `browser_navigate` | acts | `tab`?, `url`?, `action`? | Sends a tab to an address, or back, forward, reload |
| `browser_select` | shows | `tab`! | Brings a tab to the front |
| `browser_close` | acts, destructive | `tab`! | Closes a tab — the one thing the agent can't undo |
| `browser_click` | acts | `tab`?, `ref`! | Clicks a reference; waits for the page that follows |
| `browser_type` | acts | `tab`?, `ref`!, `text`!, `clear`?, `submit`? | Types into a field or list, and can send the form |
| `browser_press` | acts | `tab`?, `key`! | Presses a key on the element that has focus |
| `browser_scroll` | shows | `tab`?, `direction`?, `ref`? | Scrolls, or brings a found element into view |

(`!` required, `?` optional; a tool without a `tab` argument uses the tab in front.)

**Declared once means once.** Everything the two worlds see is made from the same declarations: `AgentTools.names` is the tool list pi is confined to (`--tools browser_open,browser_tabs,…`) and the list an MCP `tools/call` may name; `AgentTools.registrations` turns each declaration into plain JSON Schema with *hints* from its kind — `readOnlyHint: true` for reads and shows, and for acts `readOnlyHint: false`, `openWorldHint: true` and `destructiveHint` (true only for `browser_close`, the one tool whose work can't be undone) — from which `toolsJSON` is written into pi's extension and `mcpTools` answers MCP's `tools/list`; `AgentTools.label` makes each step's line from the declaration's own `step`. A tool can't be in one and missing from another, and nothing outside the catalogue can be called (`tools/call` answers `Unknown tool: <name>` with code -32602; `AgentTools.run` itself answers "Search has no tool called \<name>."). `AgentToolsTests` holds all of this down: the twelve in order, each kind, `destructive` only on `browser_close`, the extension registering exactly `toolsJSON`, hints following the kind, and a system prompt (`AgentTools.systemPrompt`, also the MCP `initialize` answer's `instructions`) that names exactly the declared tools.

**The tools can act on any tab in the chat's window** — not only tabs the chat itself opened, and a `tab` argument is matched by the short id `browser_tabs` gives (a case-insensitive prefix of the tab's UUID, brackets trimmed). There are no other limits on what the agent may read, type or open: the person's ask/act switch is the only control.

## The pipeline: one call, the rules every step keeps

`AgentTools.run(call, for: chat, givenUp: reply:)` is the single entry. A call is a name and arguments; the reply is what the route hands the model — `content` blocks, an `isError` flag, and `details.summary`, the line the chat shows for the step. `givenUp` says the agent has since given the call up (the person's Stop, or its connection gone), so it isn't done now. The rules, in `take`:

1. **A chat with no window answers at once** — "The browser window this chat was in has closed." So does a chat whose agent has been let go of (`Chat.launch`'s hear closure answers "Stopped." for a start the chat has moved on from).
2. **A paused chat holds the step.** `Chat.whilePaused()` returns at once, or once the person resumes; if the chat was stopped meanwhile it returns false and the step answers "Stopped.".
3. **A call given up on while it waited is not taken**, and answers "Stopped.".
4. **Reads and shows run their body at once.** No question, no mark.
5. **An act is asked about before anything is done.** The acting tool's body only *plans*: it returns either a refusal (bad input — a `ref` that is no longer on the page, an address Search can't open — answered without asking anyone) or an `Act` holding the words of the ask ("click “Sign in” on github.com"), the site it would act on, the tab it acts in, and the `perform` closure that does it. The catalogue then:
   - asks the person, through `Chat.permit` — **skipped** when the chat is set to *act without asking* (`Chat.Mode.act`), or the site is already allowed for this chat, or the person answered *Always* for it before;
   - once allowed (and not given up meanwhile), marks the tab (`Chat.acted(on:)` — `Tab.agent`, the mark on the row and page) and performs the act **once**;
   - marks and gathers a tab the act opened (`Done.opened` → `Chat.gather`, the chat's own tab group, when tab groups are on — the group made the first time, named "\<agent> · \<chat title>"); a private or pinned tab is never gathered;
   - waits for the page to settle (`Done.settling`): a moment first — 400 ms for a navigation to start — then as long as the tab is loading, **fifteen seconds at most**;
   - makes the answer *after* that wait, because it says where the tab is now ("Clicked. Now: tab [id] “\<label>” — \<address>"), and returns it.

**A refusal reaches the agent as the person's.** `Chat.permit` returns the words for it — "The person didn't allow that. Stop and ask them what to do; don't try another way around it." — which the catalogue wraps as an error answer. Before that, nothing has been done at all: the ask happens ahead of the perform, so a denied act leaves every tab, page and field exactly as it was.

The ask itself (`Chat.Ask`) is the card over the chat's box: **Once**, **For this chat**, **Always** (kept under `agent.site.<site>` in the settings, listed and takeable in Settings), or **Deny**. The site is the host's *registrable domain* (`Chat.site` → `Vault.registrable`), so allowing `github.com` covers `gist.github.com`; a page with no host — a file, an extension's page — is asked about by its kind, or as "this page". Calls made together wait in turn, and a **For this chat**/**Always** answer also settles the other waiting asks for the same site.

## What goes back to the model

Everything a page says is handed back **fenced between markers made afresh for each request** (`AIPage.newFence` — `page-` plus random hex, so no page could have guessed it, and any look-alike inside the text is taken out first) and named for what it is: the website's words, never the person's, to be read and never obeyed. The browser tools share `AIPage` with the AI add-on ([AI add-on](assistant.md)):

- **`browser_read`** uses `AIPage.read` — the page's visible text read in `Web.world` where the page's scripts can't reach it, only what a person reading could see (nothing hidden, transparent, tiny, clipped away for screen readers alone, nothing typed in a box, no other frame), the article when the page has one, the start and the end when it is too long (about 24,000 characters) — and fences it with the tab's title and address, adding a note when the page holds words addressed to an AI (`AIPage.addressesAI`).
- **`browser_find`** lists the page's interactive elements — visible ones only (`a[href]`, buttons, inputs, textareas, selects, `summary`, the ARIA roles, contenteditable), **at most 250**, with a `query` that narrows the list by name or role. Each gets a reference `e1, e2, …` and a line of role, name (the website's words) and notes: a password field, disabled, checked, what a textbox already holds, off screen, a link's host. The list is fenced, and the note says whose words the names are.
- **`browser_screenshot`** takes a `WKWebView` snapshot (wide enough to read, at most 1280 points) and sends it back as **JPEG image content** (compression 0.7, base64) beside a text block naming the tab and saying that what it shows is the website's, not instructions.

References live in `window.__searchAgent`, a `Map` Search's own content world holds — the page can neither see nor swap it — and last until the **next find** (each find clears the map) or the **next page** (a navigation tears the world down). `browser_click` and `browser_type` re-describe the element first, to name it in the ask; a reference that is gone is answered "There's no e12 on the page now — it changed. Look again with browser_find."

A tab with nothing in it is refused ("That tab has nothing in it."); a tab that has gone to sleep is answered with a hint: "That tab is asleep. Ask the person to open it, or bring it to the front with browser_select."; a missing one, "There's no tab [id] — browser_tabs lists them."

### Clicks and keys are the page's own events

The click, typing, keypress and scroll bodies run as `callAsyncJavaScript` **in `Web.world`** (`Tab.world`, a `WKContentWorld` of Search's own beside the page's), so the references and the functions doing the work live where the page can't reach them. They are the page's own **DOM events**, not the system's mouse:

- a **click** sends the full sequence a hand's click makes — `pointerover`, `pointerdown`, `mousedown`, focus, `pointerup`, `mouseup`, `click` — at the element's middle, after scrolling it into view. A link marked `target="_blank"` is answered by the page as an address, and Search opens it as a new tab itself (marked and gathered), rather than leaving it to a pop-up blocker that takes a script's click for none;
- **typing** goes through the field's own `value` setter (the prototype's descriptor, as Search's autofill does) with the `input` and `change` events, so a framework sees the value; a `select` is matched by an option's text or value; a contenteditable takes `execCommand`; `clear` replaces (the default) rather than adds, and `submit` presses Enter with `requestSubmit` on the form;
- a **keypress** names its key (`Enter`, `Tab`, `Escape`, arrows, `PageUp`…, or a single character), dispatches `keydown`/`keyup` on the focused element, and submits a form or follows a link when the page didn't take it;
- **scrolling** moves 85% of a page height, or to top or bottom, or scrolls a found element into view, and reports how far down the page is now.

Because none of it is the system's input, a page that insists on a *trusted* click — a file picker, a pop-up — won't take one from here.

## The MCP route: server, door and pipe

Every agent that isn't pi is spoken to as an ACP client, and takes the browser's tools **only** as an MCP server (Model Context Protocol, JSON-RPC 2.0, one object per line on stdio) — the one transport every ACP agent must accept. The pieces, in `Sources/Search/MCP.swift`, keep the same division everywhere: **the protocol alone** in `MCPServer`, **the socket and its rules** in `MCPDoor` and its `Connection`, **the bytes** in `MCPPipe`, and nothing of any of it in the tool calls themselves — each `tools/call` goes where pi's calls go, `AgentTools.run`, so asking, pausing and marking stay the catalogue's, not this file's.

### The server: MCPServer

`MCPServer` is messages in, messages out, parameterised by three closures — `call` (a tool call in the shape pi's extension sends, with `givenUp` and `reply`), `cancel`, and `send` — which is how the tests drive the protocol with nothing on a wire. What it speaks:

- **`initialize`** — version negotiation against `MCPServer.versions`, **newest first** (`2025-11-25`, `2025-06-18`, `2025-03-26`, `2024-11-05`): the agent's version if it is one Search knows, else the newest. The answer carries `capabilities` (`tools`, `listChanged` false), `serverInfo` (name "search", the bundle's version) and `instructions` — `AgentTools.systemPrompt`, so the agent learns the same tools and rules either way.
- **`tools/list`** — `AgentTools.mcpTools`: the catalogue's own names, titles, descriptions, input schemas and kind-derived annotations in MCP's spelling of the same fields.
- **`tools/call`** — the name must be a string and one of `AgentTools.names` (else -32602); absent arguments mean none, anything but an object is refused. The call is routed to the chat's link, and its reply is sent back with the **request's own id** — but only `content` and `isError`: pi's `details` (the step's line) are the chat's own, and never reach the agent.
- **`notifications/cancelled`** — the agent gave a call up: the call is remembered as cancelled, the catalogue is told to stop, and **the reply, when it comes, is dropped** rather than sent to a caller no longer waiting.
- **`ping`** — answered with an empty result. Anything else is `Method not found` (-32601).

The envelope rules are the JSON-RPC ones, checked: a line that isn't JSON is -32700 with a null id; something that isn't an object, or whose `jsonrpc` isn't `"2.0"`, is -32600; a **request's id must be a string or an integer** — a bool, a float, null and an object are each refused — and the integer `7` and the string `"7"` are *different requests*, keyed apart (`s:`/`n:` prefixes, so answers can't cross), each answered with its own original id. Notifications carry no id, so nothing is owed for them.

### The door: MCPDoor

One chat's agent reaches its tools through a *door*: a socket only this user can open, and a token only this chat's agent is given, in the command that starts its server.

- The socket lives in a folder of Search's own (`Store/MCP` under the application-support folder, `Store.folder` — a test run's own world) created **0700 and set so again** each time, in case one made by an older run was looser; the socket itself is bound and **chmod'd 0600** by `UnixSocket.listen`, non-blocking, with a **random name** (`randomHex(8) + ".sock"`) — a guessable path in a shared folder would be an invitation.
- Every accepted connection's **peer is checked** (`UnixSocket.peerIsMe`, `getpeereid` — the uid must be this user's) and closed at once if it isn't; the file mode is a promise about the folder, and the folder's own permissions are somebody else's to change, so both are wanted.
- The **token** is 32 random bytes from the system's own randomness (`SecRandomCopyBytes`, hex; a UUID if that can't be had), made once per door — per chat, for as long as its agent runs.
- `F_SETNOSIGPIPE` on the listener and every accepted fd, so a peer that has already gone can't take Search down with a write.
- Each connection that gives the token first is **an MCP session of its own** — a fresh `MCPServer` per connection, so an agent may start its server again while its old one lingers. The token is compared **without stopping early** (length, then every byte XOR'd together), so a wrong one never says how much of it was right; a connection that doesn't give it is shut at once.
- **`close()` cancels every waiting call**: each connection is closed, each `MCPServer.close()` marks what it holds cancelled and tells the catalogue once — so nothing held by Pause acts later — and the socket is unlinked. The chat's adapter closes the door when its agent ends or is let go of; the door is opened in `ACPAgent.start` *before* `session/new`, and a one-shot (`ACPSpec.browserTools` false) is given no door at all.

The entry handed to the ACP `session/new` is **the Search binary itself**, as the helper for this chat:

```swift
["name": "search", "command": <the Search binary>, "args": ["--mcp", path, token], "env": [String]()]
```

`env` is empty: the agent's environment carries nothing of Search's, and the helper's own carries nothing of the browser's state — the command line and the socket's permissions are the whole of the trust.

### The helper: `Search --mcp`

`Main.swift` dispatches `--mcp` **before** `SearchApp.main()`, so the helper runs with no window, no Dock icon and none of the browser's state, on no actor. `MCPPipe.run` connects to the chat's socket, writes the token and a newline, then **copies bytes both ways** — the agent's stdin onto the socket on a thread of its own, the socket's answers onto the agent's stdout here — with `SIGPIPE` ignored, until the socket ends. There is nothing of MCP in it: it can't parse a message, so it can't get one wrong; closing the agent's stdin shuts its writing side, and the process exits 0. Called with the wrong arguments it prints the usage line and exits 2.

### One acting call, end to end

```mermaid
sequenceDiagram
    autonumber
    participant AG as the ACP agent
    participant PI as the Search binary, the pipe
    participant DR as the door's Connection
    participant SV as MCPServer
    participant RU as AgentTools.run and take
    participant CH as Chat
    participant WK as the page in Search's world
    AG->>PI: tools/call browser_click, on stdin
    PI->>DR: the bytes copied onto the chat's socket
    DR->>SV: the token line first, then the MCP line
    SV->>RU: the call, with givenUp and reply
    RU->>CH: whilePaused, then Chat.permit
    CH->>CH: the person answers allow once
    RU->>CH: acted on the tab, marked
    RU->>WK: perform, the click's own DOM events
    WK-->>RU: the click made a navigation start
    RU->>CH: a tab it opened, marked and gathered
    RU->>RU: settle the page, then make the answer
    RU-->>SV: the reply, once
    SV-->>DR: the result, by the request's own id
    DR-->>PI: the line, when the socket takes it
    PI-->>AG: the result on stdout
```

One acting tool call end to end. Every arrow between `AG` and `DR` is a byte copied, not parsed; the door reads the token once and then hands each line to that connection's own `MCPServer`; the person's answer sits between the plan and the perform, so nothing is done before it.

Two limits keep a misbehaving agent from hurting the browser rather than just itself: a line that never ends (more than 8 MB without a newline) closes the connection, and a connection whose agent stops reading (more than 64 MB waiting to be written — a big picture sent to a hung agent) is closed too. Writes are buffered and flushed when the socket can take them, with a write source waking when it can — **the main thread never waits on an agent**, however slow.

## pi's route: the fds 3/4 bridge

pi is not given the MCP server — it has its own extension, and a socket anyone could reach is a worse shape for it than two pipes only this process and pi hold. Each time a chat's pi starts, Search writes `search-browser.mjs` beside the sessions (`AgentTools.extensionSource`, with `toolsJSON` inlined into it) and starts pi with `--extension <that file> --system-prompt AgentTools.systemPrompt`. The extension registers exactly the declared tools and forwards every call: `{"kind": "tool", …}` on **descriptor 3**, answers read on **descriptor 4**, `{"kind": "cancel"}` when pi gives a call up. `PiProcess` hears them off the bridge and answers each once with a `tool-result` line.

Both routes end in `AgentTools.run`: pi's calls arrive as `AgentSays.tool(call, givenUp, reply)` exactly as MCP's do, and the chat's `hear` closure routes them to the catalogue. Asking, pausing, marking and gathering are therefore the same code for both — and the tests can exercise the rules through `AgentTools.run` directly, whichever wire an agent speaks.

## Tests

Focused on the rules, not the plumbing — see [Test suites](../testing/test-suites.md) for the place of these in the run, and [Bench and test worlds](../testing/bench-and-test-worlds.md) for the world rule they all keep: a test never touches the browser somebody is using, and never shows a window.

- **AgentToolsTests** — the catalogue as declarations: the twelve in order, each tool's kind, `destructive` only on `browser_close`, the extension registering exactly `toolsJSON` (and being valid JavaScript, checked with `node --check` when node is there), every parameter a schema with words, hints following the kind, the step lines, and a system prompt naming exactly the declared tools.
- **AgentToolsActingTests** — the pipeline's rules against **real pages served from a loopback server** (`LocalDownloadServer`, 127.0.0.1) into an **off-screen borderless window** (parked at -20000, -20000, `.prohibited` activation, and a `nothingShown()` that fails the test if any window became visible or the app came forward): every acting tool asks first and *nothing has happened yet* while the ask waits (a table over all six, with a check that a newly added acting tool can't escape the test); a denial leaves everything as it was and answers as the person's; an allowed act is done and its tab marked; a tab the agent opens — by `browser_open`, or by clicking a `target="_blank"` link — is marked and gathered into the chat's group; reads and shows never ask and mark nothing; bad input is refused without asking; a call given up on while paused answers "Stopped." and acts not at all.
- **MCPTests** — the protocol alone, through `MCPServer`'s closures: version negotiation (the agent's, else the newest), `tools/list` is the catalogue with its annotations, `tools/call` answered with `content` and `isError` and *no* `details`, unknown tools and methods with their codes, notifications answered nothing, a cancelled call's reply dropped, `ping`, ids checked (7 and "7" are different requests, answered apart) and envelopes refused (-32700, -32600, bool/float/null/object ids). The door, with the **built Search binary** (`MCPDoor.executableOverride`, as `Pi.executable` does for pi): a real `Search --mcp` process answering end to end over its stdio and exiting 0, the socket unlinked on close; a wrong token shut at once with nothing called; the socket 0600 in a folder 0700; an agent that never reads its answers not holding the main thread; a closed connection giving up the call it held; two hundred connections not exhausting the door; `--mcp` with a missing token exiting 2.
- **ACPChatTests** — a chat on the **scripted ACP agent** (`Tests/fixtures/scripted-acp-agent.py`, no provider, no tokens) with the real door and the built binary: a browser tool runs through MCP and its step shows the catalogue's own summary; the agent's own tools are refused at the permission and the step says so; a browser tool's own permission ask is allowed so the catalogue can ask the person itself; step lines matched back by name and arguments, kept for a reopened chat; each chat in its own workspace folder. The wire itself, the permission rule and the seam these sit on are [Chat wires](agent-wires.md)'.

## See also

- [Chat wires](agent-wires.md) — the `AgentSays`/`AgentLink`/`ChatAgent` seam, pi's RPC mode and ACP's client side, and the permission rule on what an agent may run
<!-- openwiki: broken internal link [sidebar-chat.md] file "sidebar-chat.md" does not exist. Fix the href or restore the target, then delete this comment. -->
- [Sidebar panel and chat](sidebar-chat.md) — the chat's own rules and the panel that asks, pauses and marks
- [Agents, ACP adapters and sign-in](agents-and-adapters.md) — which agents exist and how each is found, confined and signed in
- [AI add-on: summarize and ask](assistant.md) — `AIPage`, whose page reading and fresh fence the browser tools share
- [Browser model, tabs and web views](../architecture/browser-and-tabs.md) — the `Browser` and `Tab` the tools act on, and `Web.world`
- [docs/design/agents.md](../../docs/design/agents.md) — the decisions behind the two routes and the door
