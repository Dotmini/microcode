# Windows ⇄ macOS parity — status 2026-11-29

Audit of `Windows/MicroCodeNative/` on `main` @ `2a7e1db` against [README.md](README.md) (§0–§8) and the
[2026-11-29 screen captures](screenshots/index.md). Read-only review of the code (file:line below is the Windows
source unless prefixed `swift:`). Security findings are summarized by area only; the detailed list was shared with
the maintainers privately.

## Verdict

The Windows build is a large, working WPF / .NET Framework 4.8 app (≈35–40 % of the spec). UI shell, editor tabs,
terminal (ConPTY), notebook, API Studio, IDE browser, agent loop basics, plan/approval cards, MCP client, PNS and the
**ot1 co-editing algorithm** are well along. It does **not** follow §2 (no Rust core / UniFFI reuse, no
`--acp-server`), and the §5.1 config layer, §5.2 credential store, subscription & enterprise modes, ACP JSON-RPC,
agent-loop robustness and all of §6 (signing, installer, updates, crash reporting, accessibility, localization) are
missing. Three local servers (phone companion, MCP/auth bridge, collaboration host) need hardening before release.

## Feature table

| Spec § | Feature | Status | Windows file(s) | What's left |
|---|---|---|---|---|
| 0.4 | MicroCode AI edition | partial | App.cs; Views/MainWindow.cs | Build-time edition; hide mode switcher & non-AI settings |
| 0.1 | Stack & packaging | different / missing | build.cmd | WPF/.NET 4.8 via csc; no MSIX/Velopack, signing, update feed |
| 1.1 | Window shell, 3 columns, splitters | partial | MainWindow.cs; Agent/Inspector.cs | Min size 1200×800, splitter accent, inspector min 120 |
| 1.1 | Close→hide, AI taskbar badge, quit dialog | missing | MainWindow.cs; App.cs | App exits on close |
| 1.1 | Mica/Acrylic, auto-healer scrim | missing | Core/Native.cs | — |
| 1.2 | Header pills, More/Actions/… menus | done | MainWindow.cs | Presence avatars; Preview menu: USB section + footer (see screenshot 04) |
| 1.3 | Agent sidebar | partial | Agent/Agent.cs | Header search, WORKSPACE FILES tree, context menu |
| 1.3 | Editor sidebar (navigator, git, search) | done | Views/XcodeSidebar.cs | Issue Navigator is static |
| 1.4 | Tabs, preview, terminal | done | Views/EditorArea.cs | — |
| 1.4 | Inline Edit Ctrl+K | partial | EditorArea.cs | Key binding; Accept/Reject instead of whole-buffer replace |
| 1.4 | PROBLEMS / ANALYSIS tabs | missing | EditorArea.cs | Static text |
| 1.5 | Mode shortcuts | different | MainWindow.cs | Spec: Ctrl+Alt+N |
| 1.5 | Notebook | partial | Notebook/NbView.cs; NbModel.cs | Auto ENV, CUDA/DirectML group, remote targets |
| 1.5 | Playground | partial | Views/ModeViews.cs | Data toggle, device-frame preview, Run All |
| 1.5 | Science | different | Views/Studios.cs | Project / Structure / Results / Paper tabs (screenshots 29, 71–73) |
| 1.5 | SSH Remote Explorer | partial | Studios.cs | Terminal/Files/Info tabs, presets |
| 1.5 | Embed & IoT | partial | Studios.cs | 2 of 10 tools, AI panel |
| 1.5 | IDE Browser, API Studio | done | Views/IdeBrowser.cs; Views/ApiStudio.cs | — |
| 1.5 | Extension Studio | partial | Studios.cs | Install .VSIX, README pane |
| 1.5 | DB / Container / CI/CD | partial / done | Studios.cs | DB connections list |
| 1.6 | Transcript virtualization, throttled autoscroll | missing | Agent/Agent.cs | Full rebuild per change; ScrollToEnd every 50 ms |
| 1.6 | Bubbles, queue, thinking, tool rows | partial | Agent.cs | 14-line collapse, Steer Now, working card |
| 1.6 | Per-hunk accept/reject | partial / missing | Agent/DiffViews.cs | Shown after apply; whole-file revert only |
| 1.6 | Tool approval, plan review | done | Agent.cs; Agent/AgentPanels.cs | — |
| 1.6 | Model picker from catalog | partial | Agent.cs; Agent/AIConfig.cs | BYOK lists are literals |
| 1.7 | Welcome, onboarding, Settings | done / partial | Views/WelcomeScreen.cs; Views/FirstLaunch.cs; SettingsSheet.cs | Templates as data; Windows-appropriate entries |
| 1.7 | Runtime Manager, SubAgent Monitor, Agent Ecosystem, Connections wizard, Commit / New File sheets | missing | — | Screenshots 23–26c, 40, 74 |
| 1.8 | Theme table | done | Core/ThemeTable.g.cs | Generated C#, not JSON |
| 1.9 | Keymap file | missing | MainWindow.cs | Hard-coded bindings; Ctrl+Alt+R clash |
| 1.10 | Streaming throttle, deferred startup | different / missing | Agent.cs; App.cs | Fixed 50 ms; servers start synchronously |
| 2 | Rust core reuse, `--acp-server`, eval/probe triggers | missing | build.cmd; App.cs | `--pns-daemon` done |
| 3.1 | Transcript store & schema | different | Agent.cs | Not .arx / Mac compatible |
| 3.1 | Concurrent chats | missing | Agent.cs | — |
| 3.1 | Retry/backoff, failover, continuation, compaction, stall breakers, watchdog | missing | Agent/AgentRunner.cs | Iteration cap 500 (spec 128) |
| 3.1 | Claim-vs-evidence check | done | AgentRunner.cs; Agent/ClaimCheck.cs | Remove the extra keyword "Evidence Guard" |
| 3.1 | No legacy nags | partial | Agent.cs; AgentRunner.cs | Remove "finish in 3–6 iterations" / "Continue the task." |
| 3.1 | Memory, FollowUpIntent | different / missing | Acp.cs | — |
| 3.2 | Managed workspace dir | done / different | AgentPanels.cs | Repo copy should win; `task.md` must not be a generic checklist |
| 3.2 | Rules files | partial | Agent/RulesEngine.cs; Agent/Skills.cs | 8,000-char cap, `project.md`, `MICROCODE.md`, no double injection |
| 3.3 | Prompt layout, cache markers | missing | Agent.cs; AgentRunner.cs | — |
| 3.4 | Tool pipeline & tool set | partial | AgentRunner.cs | ~30 tools missing; `codebase_search` alias bug |
| 3.4 | Hooks | done | RulesEngine.cs | — |
| 3.4 | Privacy guard / vault | missing | AgentPanels.cs | — |
| 3.5 | Approval modes | done / partial | AgentRunner.cs | Destructive-command patterns; per-action Always Allow |
| 3.5 | Plan mode | partial | AgentRunner.cs; Mcp.cs | Write paths that bypass plan mode |
| 3.6 | Providers & dialects | partial / different | AIConfig.cs; AgentRunner.cs | Registry as data; tool-call accumulator by call id; text-bridge dialect |
| 3.6 | Model catalog | partial | Dotmini.cs | 15-min TTL, list from server |
| 3.7 | Skills | partial | Skills.cs | 6 of 16 roots, built-ins, BM25, `/skill-id` |
| 3.8 | MCP server bridge | partial (needs hardening) | Agent/Dotmini.cs; Agent/Mcp.cs | Spec tool names, SSE/run routes, auth |
| 3.8 | MCP client | done / partial | Mcp.cs | Legacy SSE, RFC 8707/9207, refresh |
| 3.9 | ACP host | partial | Agent/Acp.cs | JSON-RPC sessions; 7 of 13 agent kinds |
| 3.10 | Sub-agents, swarm | partial / missing | Acp.cs | Depth & concurrency limits, swarm |
| 3.10 | PNS + `--pns-daemon` | done | Agent/Pns.cs | — |
| 4.1 | Email sign-in / sign-up / recover | done | Dotmini.cs | — |
| 4.1 | Google OAuth PKCE + callback validation | different | Dotmini.cs | Implement PKCE + state |
| 4.1 | Protocol registration, single instance | partial | Dotmini.cs; App.cs | Mutex + named pipe |
| 4.2 | Platform key, gateway, billing | partial | Dotmini.cs; SettingsSheet.cs | Client header, polling, prices from server |
| 4.3 | Subscription mode + local subscription gateway | missing | AIConfig.cs | Throws today |
| 4.4 | Enterprise | missing | AIConfig.cs | Throws today |
| 5.1 | Typed config layer | missing | — | Endpoints, ports, prices, model lists are literals |
| 5.2 | Credential store | different | Dotmini.cs | Credential Manager under spec names |
| 5.3 | Local LLM discovery / gateway | partial / missing | Agent.cs | Ports, LAN scan, DNS-SD, gateway |
| 5.4 | Mobile Connect | partial (needs hardening) | Mobile/PhoneCompanion.cs | Preview ports, `/api/run`, notifications |
| 5.5 | Collaboration | partial (needs hardening) | Collab/* | See below |
| 5.6 | Cloud GPU | partial | Studios.cs | Top-up, budget cap, idle stop |
| 5.7 | SSH | partial | Studios.cs | Interactive shell, host-key prompt |
| 5.8 | Runtime Manager / Arc | missing | — | Screenshot 40 |
| 6 | Production checklist | missing | — | Signing, installer, updates, logs, telemetry opt-in, accessibility, localization |

## Collaboration (ot1) interop

- **Algorithm: identical to macOS.** `Collab/CollabTextOperation.cs` was compiled unmodified on .NET 9 and run
  against vectors from the Swift reference (`MicroCode/Services/CollabTextOperation.swift`): 4,000 random operation
  pairs (Thai, emoji, surrogates) and 300 three-client host-log rounds — 44,610 checks, all passed.
- **Wire format matches:** `hello`/`assignedIdentity` caps, `op`, `opError` snapshot, `opSync`, `POST /api/collab/op`,
  `GET /api/collab/ops`, ack by `opId`, resync queue, reconnect catch-up, fsEvent `revision`. The line-based
  `CollabMerge` is no longer applied to ot1 peers.
- **Blocks Mac ⇄ Windows today:** the Windows peer does not send the room code (`X-Collab-Code`) on its HTTP calls, so
  a Mac host rejects bundle/sync/file/op requests.
- **Regression on `main`:** merge `1026f9a` dropped the editor bridge (flush unsent keystrokes, apply operations in
  place with caret mapping, cancel stale debounced pushes), the room-credential checks and the deep-link confirm /
  single-instance code from `ccc761c`. That work still exists on `origin/windows/native-port` (`03a9518`) and should be
  restored; without it typing during a remote edit can lose characters and carets jump.
- **Invite links:** `/` always serves the browser editor (no browser-guest opt-in); `/join` lacks the install link and
  the confirm prompt before joining.
- Also: ops poll at 1,200 ms (spec ≈700 ms), no DNS-SD, no Swift↔C# vector test in CI.

## Fix priorities

1. Harden the three local servers (phone companion, MCP/auth bridge, collaboration host): loopback/Origin/Host
   checks, no wildcard CORS, per-launch tokens, room credential on every collab route. *(Details shared privately.)*
2. Collab peer: send `X-Collab-Code` on every HTTP call (Mac-host interop).
3. Restore `03a9518`'s editor bridge, deep-link confirm and single-instance pipe on `main`; add a Swift↔C# vector test.
4. Auth: real PKCE + state for Google OAuth; verify MCP OAuth `state`.
   *Status 2026-11-30 (branch `claude/windows-hardening-collab`): items 1–4 done — `LocalServerTrust`, loopback / Host /
   Origin checks and no wildcard CORS on all three servers, per-launch bridge token for `/mcp` and `/v1/auth/deeplink`, room
   credential on every collab route and the WebSocket, `X-Collab-Code` on every peer call, 03a9518's editor bridge, deep-link
   prompts and single-instance pipe ported onto main, PKCE S256 + state for Google and state for MCP OAuth. Still open from
   item 3: the Swift↔C# vector test in CI and the browser-guest opt-in / `/join` install link.*
5. §5.1 config layer — move endpoints, ports, prices, model lists out of code.
6. §5.2 credential store; keep secrets out of URLs, argv and crash logs.
7. Agent loop: retry/backoff, failover, continuation, compaction, stall breakers, watchdogs, cap 128, remove nags.
8. Subscription mode and the local subscription gateway; ACP JSON-RPC host.
9. Transcript virtualization and throttled autoscroll.
10. Release basics: signing, installer, auto-update.

## macOS issues found during the 2026-11-29 walk-through

Do **not** copy these into Windows; they are Mac bugs to fix:

| Where | Issue | Screenshot |
|---|---|---|
| Agent ▸ Task, Science plan bar, Implementation Plan bar | Managed `task.md` template renders its HTML comments (`<!-- microcode:managed-task -->`, `<!-- Describe the objective here -->`); the plan bar with Approve/Reject appears even for one-step requests | 19, 29, 76 |
| Code Editor ▸ Run on `.html` | `Error: Language 'html' not supported yet.` — should open the web preview; console also does not switch to OUTPUT on Run | 75 |
| Embed & IoT Studio editor | First characters of each line are clipped (`#include` shows as `clude`) | 32 |
| Source Control ▸ History | Relative time wrong ("16 seconds ago" for a 20-minute-old commit) | 61 |
| Context Inspector ▸ Agent Activity | Shows activity from another workspace | 39 |
| Claim check | Flagged a successful `dotnet build` (stderr "MSBuild server unavailable" line) as a failed run | 39 |
| Runtime Manager | Node.js version shown as `vv22.23.2` | 40 |
| Database Studio | Connection field draws the placeholder over the value | 35 |
| About | Copyright year still 2025 | 54 |
