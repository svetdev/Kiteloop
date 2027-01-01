# Capability-to-test map

Feature-to-test mapping. Each capability should have a corresponding test before shipping.

Legend: `[x]` = implemented + tested, `[~]` = implemented, no test, `[ ]` = planned

---

## Claude Code cockpit

### Runtime Layer

| Status | Feature | Source | Test |
|--------|---------|--------|------|
| [x] | Stream event parsing (JSON from stdout) | `Runtime/ClaudeCodeCLIRuntime.swift` | `Runtime/ClaudeCodeCLIRuntimeTests.swift` |
| [x] | Line framing across read boundaries (partial/split lines, split UTF-8) | `Runtime/LineBuffer.swift` | `Runtime/LineBufferTests.swift` |
| [x] | Stream event model + decoding | `Models/Chat/StreamEvent.swift` | `Runtime/StreamEventParsingTests.swift` |
| [x] | Multimodal attachments (image + text) | `Runtime/ClaudeCodeCLIRuntime.swift` | `Runtime/ClaudeCodeCLIRuntimeAttachmentTests.swift` |
| [~] | Agent runtime protocol (spawn/stream/interrupt/stop) | `Runtime/AgentRuntime.swift` | — |
| [~] | Session resumption (`--resume`) | `Runtime/ClaudeCodeCLIRuntime.swift` | — |
| [~] | Session forking (`--fork-session`) | `Runtime/ClaudeCodeCLIRuntime.swift` | — |
| [x] | Permission prompts read and answered on the session's own pipes (`control_request` / `control_response`): a call waiting on leave, a question taken back, mode change, one task stopped | `Runtime/PermissionPrompt.swift` | `Runtime/PermissionPromptTests.swift` |
| [x] | Prompts routed to the session's listener, not a turn's stream — between turns and before anyone listens included | `Runtime/ClaudeCodeCLIRuntime.swift` | `Runtime/ClaudeCodeCLIRuntimePermissionPromptTests.swift` |
| [x] | Permission cards: a call (allow once / always / deny), the model's questions with choices, an offered plan — open, answer once, lapse | `Services/Agents/PermissionCards.swift` | `Services/Agents/PermissionCardsTests.swift` |
| [x] | A session's prompts become chat cards and the agent waits on you until answered; a subagent's call names its task; live `/mode`; stop one running task | `ViewModels/ChatViewModel.swift` | `ViewModels/ChatViewModelPermissionPromptTests.swift` |
| [x] | Permission and choices cards in the chat | `Views/Chat/PermissionCard.swift` | `Views/PermissionCardTests.swift` |
| [x] | Remembered "Always allow…" rules listed in Project Settings, each removable (the CLI's `.claude/settings.local.json`) | `Services/Agents/RememberedPermissions.swift` | `Services/Agents/RememberedPermissionsTests.swift` |
| [x] | Context compaction (the CLI's `/compact` sent to the live session) | `ViewModels/ChatViewModel.swift` | `ViewModels/ChatViewModelSlashCommandTests.swift` |
| [~] | Hook event capture (`--include-hook-events`) | `Runtime/ClaudeCodeCLIRuntime.swift` | — |

### Models

| Status | Feature | Source | Test |
|--------|---------|--------|------|
| [~] | Message model (text/thinking/toolCall/toolResult/approval/image/error) | `Models/Chat/Message.swift` | — |
| [~] | Agent model (state machine, tools, permission mode — `auto` by default, skills, effort, budget) | `Models/Agents/Agent.swift` | — |
| [~] | AgentTemplate (reusable configs, 13 avatars, backward-compat decoder) | `Models/Agents/AgentTemplate.swift` | — |
| [~] | KiteloopProject (.kiteloop/ directory structure) | `Models/Settings/KiteloopProject.swift` | — |
| [~] | KiteloopEvent (14 event types for inter-agent coordination) | `Models/Agents/KiteloopEvent.swift` | — |
| [~] | ChatAttachment (image/text files, MIME detection) | `Models/Chat/ChatAttachment.swift` | — |
| [~] | StreamEvent (system/thinking/text/toolUse/toolResult/image/hook/mcpToolCall/result) | `Models/Chat/StreamEvent.swift` | — |
| [x] | Skill (frontmatter parser, source detection) | `Models/Agents/Skill.swift` | `Models/Agents/SkillTests.swift` |
| [~] | ProjectConfig (model, permission mode, denied tools, effort, budget, OTLP, Bedrock) | `Models/Settings/KiteloopProject.swift` | — |
| [~] | MCPConfig (per-agent MCP server definitions) | `Models/Settings/MCPConfig.swift` | — |
| [~] | OTLPConfig (tracing export config) | `Models/Settings/OTLPConfig.swift` | — |
| [x] | BedrockConfig (AWS Bedrock proxy config) | `Models/Settings/BedrockConfig.swift` | `Models/Settings/BedrockConfigTests.swift` |

### UI — Chat

| Status | Feature | Source | Test |
|--------|---------|--------|------|
| [~] | Chat view (streamed messages + scroll) | `Views/Chat/ChatView.swift` | — |
| [~] | Message bubble (markdown, images, errors) | `Views/Chat/MessageBubble.swift` | — |
| [~] | Selectable markdown (NSTextView, drag-select) | `Views/Chat/SelectableMarkdownView.swift` | — |
| [~] | Tool call view (collapsible with diffs/output) | `Views/Chat/ToolCallView.swift` | — |
| [x] | Folded tool calls (two or more calls in a row are one line naming how many steps and of what kind, opened by a click; open while their turn runs and closed when it ends; a failed call, one not yet answered and one whose task is running keep their own row; the find bar opens the fold its match is in; off in Settings > General) | `Services/Chat/ToolCallFolding.swift`, `Views/Chat/ToolCallFoldRow.swift`, `Views/Chat/ChatView.swift` | `Services/Chat/ToolCallFoldingTests.swift`, `Views/ChatViewRowTests.swift` |
| [~] | Input bar (send, stop, attach, local-text perf) | `Views/Chat/InputBar.swift` | — |
| [~] | Slash command autocomplete (`/` popover) | `Views/Chat/SlashCommandPopover.swift` | — |
| [~] | Ask-human bubble (agent questions) | `Views/Chat/AskHumanBubble.swift` | — |
| [x] | Syntax highlighting (Highlightr) | `Views/Chat/MarkdownRenderer.swift` | — |
| [~] | Image content rendering | `Views/Chat/ImageContentView.swift` | — |
| [~] | Copy button (code blocks) | `Views/Chat/CopyButton.swift` | — |
| [~] | Search bar (message search) | `Views/Chat/SearchBar.swift` | — |

### UI — Navigation & Settings

| Status | Feature | Source | Test |
|--------|---------|--------|------|
| [~] | Main window (project context, sidebar) | `Views/MainWindow.swift` | — |
| [~] | Project sidebar + picker | `Views/Sidebar/KiteloopSidebar.swift`, `Views/MainWindow.swift` | — |
| [~] | Menu bar status indicator | `Views/MenuBar/MenuBarView.swift` | — |
| [~] | Settings view | `Views/Settings/AppPreferencesView.swift` | — |
| [~] | New agent sheet | `Views/NewAgentSheet.swift` | — |
| [~] | Team settings | `Views/Settings/ProjectSettingsView.swift` | — |
| [~] | Template editor/list | `Views/Settings/AgentCatalogView.swift` | — |
| [~] | Agent avatar view (Rive + fallback initials) | `Views/Components/AgentAvatarView.swift` | — |
| [~] | Project picker view (recents on the home screen) | `Views/MainWindow.swift` | — |
| [~] | Project menu (open, recents, tab reorder) | `Views/MainWindow.swift` | — |
| [x] | Waiting on you — cross-project approval gates and unanswered questions in one drawer, each row opening where it is cleared | `Services/Coordinator/WaitingOnYou.swift`, `Views/Portfolio/WaitingOnYouDrawer.swift` | `Services/Coordinator/WaitingOnYouTests.swift` |
| [x] | Stale item sweep — an open backlog item nothing has touched in 28 days is flagged in the Waiting on you drawer, read from the shared backlog branch's own git history; never moves, demotes or archives anything | `Services/Autopilot/StaleItemSweep.swift` | `Services/Autopilot/StaleItemSweepTests.swift` |
| [x] | Backlog lanes in the epic view — each open item shows `now` or `later` and its menu flips it ("Run now" / "Back to later") without leaving its epic; a Now section above the epics lists every now item in run order, tagged with its epic, and says so when nothing is marked | `Views/Portfolio/EpicBacklogView.swift`, `ViewModels/BacklogViewModel.swift` | `ViewModels/BacklogViewModelLaneMigrationTests.swift` |

---

## Multi-agent team

### Multi-Agent Orchestration

| Status | Feature | Source | Test |
|--------|---------|--------|------|
| [~] | Orchestrator (route messages, manage agents, compose prompts) | `Services/Agents/Orchestrator.swift` | — |
| [~] | Agent state machine (idle/working/waitingForHuman/crashed) | `Models/Agents/Agent.swift` | — |
| [~] | Agent catalog (8 predefined: Coder, Reviewer, Researcher, Frontend, Infra, QA, Designer, Data) | `Models/Agents/PredefinedTemplates.swift` | — |
| [~] | hire_agent / fire_agent tools (dynamic team composition) | `ViewModels/ChatViewModel.swift` | — |
| [x] | Team changes wait on a person — with `"agentChangesNeedingApproval": ["team"]` in `~/.kiteloop/global-config.json`, an agent's `hire_agent` / `fire_agent` call stops on an approval card in its chat (who asked, the team before and after, Approve / Deny) and applies only if approved, one change waiting at a time and no other route to those tools applying one; each decision — approved, denied, or abandoned when the agent was stopped, restarted or the app quit before an answer — is one line in `~/.kiteloop/config-changes.jsonl`, naming the project and chained to the line before it by hash, written before the change applies; an approval that cannot be written is refused. Unset, the default, they apply at once | `ViewModels/ChatViewModel.swift`, `Views/Chat/ConfigChangeCard.swift`, `Services/Settings/ConfigChangeLog.swift`, `Services/Projects/TeamChangeCards.swift` | `ViewModels/ChatViewModelConfigChangeTests.swift`, `Services/Settings/ConfigChangeLogTests.swift`, `Services/Projects/TeamChangeCardsTests.swift` |
| [x] | Configuration changes over the control API wait on a person — a call that changes what agents are allowed to do or what Kiteloop does unattended (agents, project and app settings, MCP servers, autopilot, the coordinator, routines, device registrations — not a backlog item, memory or knowledge), made with the operator token or a scoped token, is held open until it is approved or declined from the Waiting on you drawer or `POST /v1/config-changes/{id}/answer` (a human gate); the card and `GET /v1/attention` name the caller, the call and its body with secrets left out, a change outlives its request — a caller whose request timed out finds it with `GET /v1/config-changes`, an approval applies it whether or not the caller is still connected, and `GET /v1/config-changes/{id}` answers the credential that asked (and nobody else's token) with what became of it; a card still waiting at quit is logged as abandoned; each decision is written to `~/.kiteloop/config-changes.jsonl` before the change applies, and `agentAPIChangesNeedApproval` (on by default) switches it off | `Services/Control/ConfigChangeGate.swift`, `Services/Settings/HeldConfigChanges.swift`, `Services/Control/ConfigChangeReport.swift`, `Services/Control/KiteloopControlServer+ConfigChanges.swift`, `Views/Portfolio/HeldConfigChangeCard.swift` | `Services/Control/ConfigChangeGateTests.swift`, `Services/Settings/HeldConfigChangesTests.swift`, `Services/Control/ConfigChangeReportTests.swift`, `Services/Control/KiteloopControlServerConfigChangeGateTests.swift` |
| [~] | Tool interception (publish_event, propose_memory, ask_human) | `Services/Agents/ToolInterceptor.swift` | — |
| [~] | Agent-triggered notifications | `Services/Agents/Orchestrator.swift` | — |
| [x] | An agent the person stopped stays stopped until they, or a routine, workflow, event or autopilot run they set up, starts it; another agent's message is refused with a line naming it; the Stop outlives a relaunch | `Services/Agents/StoppedAgents.swift`, `Services/Agents/Orchestrator+StoppedAgents.swift` | `Services/Agents/StoppedAgentsTests.swift`, `Services/Agents/OrchestratorStoppedAgentsTests.swift` |

### Event System

| Status | Feature | Source | Test |
|--------|---------|--------|------|
| [x] | EventBus (pub/sub, JSONL persistence, replay) | `Services/Agents/EventBus.swift` | `Services/Agents/EventBusTests.swift` |
| [x] | SubscriptionEngine (auto-trigger agents on events) | `Services/Agents/SubscriptionEngine.swift` | `Services/Agents/SubscriptionEngineTests.swift` |
| [~] | 14 event types (prReady, reviewComplete, taskComplete, etc.) | `Models/Agents/KiteloopEvent.swift` | — |

### Memory & Context

| Status | Feature | Source | Test |
|--------|---------|--------|------|
| [x] | MemoryManager actor (compose prompts with memory + context + skills) | `Services/Memory/MemoryManager.swift` | `Services/Memory/MemoryManagerTests.swift` |
| [x] | Per-agent memory (`.kiteloop/agents/{id}/memory.md`) | `Services/Memory/MemoryManager.swift` | `Services/Memory/MemoryManagerTests.swift` |
| [x] | Shared project context (`.kiteloop/context.md`) | `Services/Memory/MemoryManager.swift` | `Services/Memory/MemoryManagerTests.swift` |
| [x] | Memory proposals (human approval workflow) | `Services/Memory/MemoryManager.swift` | `Services/Memory/MemoryManagerTests.swift` |
| [~] | Memory browser UI | `Views/Memory/MemoryBrowserView.swift` | — |
| [~] | Memory proposal UI (approve/reject/edit) | `Views/Memory/MemoryProposalView.swift` | — |
| [~] | Memory view model | `ViewModels/MemoryViewModel.swift` | — |
| [x] | Claude CLI memory in the Memory tab (read, filter, edit, delete the project's `~/.claude/projects/<slug>/memory/` notes) | `Services/Memory/ClaudeMemoryStore.swift`, `ViewModels/ClaudeMemoryViewModel.swift`, `Views/Memory/ClaudeMemoryPane.swift` | `Services/Memory/ClaudeMemoryStoreTests.swift`, `ViewModels/ClaudeMemoryViewModelTests.swift` |
| [x] | Librarian consolidation pass (proposes merges/deletions/archival, applies nothing) | `Services/Memory/MemoryLibrarian.swift`, `Services/Memory/MemoryLibrarianPass.swift` | `Services/Memory/MemoryLibrarianTests.swift` |
| [x] | Project context auto-seeding (README, stack, structure) | `Services/Projects/ProjectContextSeeder.swift` | `Services/Projects/ProjectContextSeederTests.swift` |

### Cross-Project & Specialists

| Status | Feature | Source | Test |
|--------|---------|--------|------|
| [x] | @mention parsing (invoke specialists inline) | `Services/Chat/MentionParser.swift` | `Services/Chat/MentionParserTests.swift` |

---

## Workflows, skills and sessions

### Workflows

| Status | Feature | Source | Test |
|---|---|---|---|
| [x] | Clean-code loop: specify → implement → verify → clean → harden → review → qa → human gate, tool failures looping back to the coder (`start_clean_code_loop`) | `Services/Workflow/CleanCodeLoopBuilder.swift` | `Services/Workflow/CleanCodeLoopBuilderTests.swift` |
| [x] | Improvement loop: implement → test → review → done with back-edges (`start_improvement_loop`) | `Services/Workflow/ImprovementLoopBuilder.swift` | `Services/Workflow/ImprovementLoopBuilderTests.swift` |
| [x] | QA flow for a `flow:qa` item: specify → worker → clean → harden → reviewer → qa → done around the autopilot's run, driven by the project's `kiteloop-qa.json`, failures back to the worker and the QA report on the item | `Services/QA/QAFlowStages.swift` | `Services/QA/QAFlowTests.swift` |

### Skills & Commands

| Status | Feature | Source | Test |
|--------|---------|--------|------|
| [x] | Skill model (YAML frontmatter parser) | `Models/Agents/Skill.swift` | `Models/Agents/SkillTests.swift` |
| [x] | SkillRegistry (scan plugins/user/project dirs) | `Services/Agents/SkillRegistry.swift` | `Services/Agents/SkillRegistryTests.swift` |
| [x] | Skill injection into system prompts | `Services/Memory/MemoryManager.swift` | `Services/Memory/MemoryManagerTests.swift` |
| [~] | `/command` invocation (rewrite message with skill body) | `ViewModels/ChatViewModel.swift` | — |
| [~] | Slash command autocomplete popover | `Views/Chat/SlashCommandPopover.swift` | — |

### Slash Commands (Built-in)

| Status | Feature | Source | Test |
|--------|---------|--------|------|
| [~] | `/clear` — reset conversation | `ViewModels/ChatViewModel.swift` | — |
| [~] | `/cost` — show session cost/tokens | `ViewModels/ChatViewModel.swift` | — |
| [~] | `/model [name]` — switch model | `ViewModels/ChatViewModel.swift` | — |
| [~] | `/effort [level]` — set effort | `ViewModels/ChatViewModel.swift` | — |
| [~] | `/fork` — branch session from checkpoint | `ViewModels/ChatViewModel.swift` | — |
| [x] | `/compact` — compact the context in-session | `ViewModels/ChatViewModel.swift` | `ViewModels/ChatViewModelSlashCommandTests.swift` |
| [~] | `/thinking [on\|off\|N]` — toggle extended thinking | `ViewModels/ChatViewModel.swift` | — |
| [~] | `/context` — show context window usage | `ViewModels/ChatViewModel.swift` | — |
| [~] | `/recap` — ask agent for conversation summary | `ViewModels/ChatViewModel.swift` | — |
| [~] | `/doctor` — run environment diagnostics | `ViewModels/ChatViewModel.swift` | — |
| [~] | `/fast` — toggle sonnet ↔ opus | `ViewModels/ChatViewModel.swift` | — |
| [~] | `/history` — show session history | `ViewModels/ChatViewModel.swift` | — |
| [~] | `/goal <condition>` — autonomous loop until condition met | `ViewModels/ChatViewModel.swift` | — |
| [~] | `/loop [instruction]` — autonomous loop (manual stop) | `ViewModels/ChatViewModel.swift` | — |
| [~] | `/undo` — remove last conversation turn | `ViewModels/ChatViewModel.swift` | — |

### Session Management

| Status | Feature | Source | Test |
|--------|---------|--------|------|
| [~] | Session resume (`--resume`) | `Runtime/ClaudeCodeCLIRuntime.swift` | — |
| [~] | Session fork (`--fork-session`) | `Runtime/ClaudeCodeCLIRuntime.swift` | — |
| [~] | Context compaction | `ViewModels/ChatViewModel.swift` | — |
| [~] | Message persistence (`.kiteloop/agents/{id}/messages.json`) | `ViewModels/ChatViewModel.swift` | — |

### Observability

| Status | Feature | Source | Test |
|--------|---------|--------|------|
| [x] | Trace store (in-memory + JSONL persistence) | `Services/Metrics/TraceStore.swift` | `Services/Metrics/TraceStoreTests.swift` |
| [x] | Trace view model | `ViewModels/TraceViewModel.swift` | `ViewModels/TraceViewModelRefreshTests.swift` |
| [x] | Trace viewer (timeline, cost) | `Views/Traces/TraceListView.swift` | `ViewModels/TraceViewModelRefreshTests.swift` |
| [~] | Trace detail view | `Views/Traces/TraceDetailView.swift` | — |
| [x] | Cost tracking (per-agent, per-day, JSONL) | `Services/Metrics/CostTracker.swift` | `Services/Metrics/CostTrackerTests.swift` |
| [x] | Status line (polls command, shows model/cost/context%) | `Services/Agents/StatusLineService.swift` | `Services/Agents/StatusLineServiceTests.swift` |
| [~] | Context window % indicator (live from stream events) | `ViewModels/ChatViewModel.swift` | — |
| [x] | Notification store (pending/resolved/dismissed, 7-day prune) | `Services/Foundation/NotificationStore.swift` | `Services/Foundation/NotificationStoreTests.swift` |
| [x] | macOS notifications (task complete, errors) | `Services/Control/NotificationService.swift` | `Services/Control/NotificationServiceTests.swift` |
| [x] | Kiteloop's own sounds per cue (finished, needs you, stopped), with a Settings choice of Kiteloop / System / Off and previews | `Services/Foundation/SoundCue.swift`, `Services/Foundation/SoundCues.swift`, `Views/Settings/SoundSettingsSection.swift` | `Services/Foundation/SoundCueTests.swift`, `Services/Foundation/SoundCuesTests.swift` |
| [~] | Notification list view | `Views/Notifications/NotificationListView.swift` | — |
| [~] | Notification badge (unread count indicator) | `Views/Notifications/NotificationBadge.swift` | — |
| [x] | Store read/write failure reporting (error row + Diagnostics line, one row per store+operation) | `Services/Foundation/StoreProblemReporter.swift` | `Services/Foundation/StoreProblemReporterTests.swift` |
| [x] | Undecodable JSON store quarantined aside (`<name>.unreadable-<timestamp>`) and reported instead of overwritten | `Services/Foundation/QuarantiningJSONFile.swift` | `Services/Foundation/QuarantiningJSONFileTests.swift` |

### Templates & Configuration

| Status | Feature | Source | Test |
|--------|---------|--------|------|
| [~] | Agent templates (save/load/instantiate) | `Services/Projects/TeamConfigManager.swift` | — |
| [x] | Template store (CRUD persistence layer) | `Services/Agents/AgentCatalogStore.swift` | `AgentCatalogStoreTests.swift` |
| [x] | Agent catalog store (task specialists) | `Services/Agents/AgentCatalogStore.swift` | `AgentCatalogStoreTests.swift` |
| [x] | Pack inspection (File > Inspect Pack…: what a `pack.json` folder would add and be allowed to do, read-only, secret names never values) | `Models/Projects/PackManifest.swift`, `Services/Projects/PackInspector.swift` | `Services/Projects/PackInspectorTests.swift` |
| [x] | Pack install (File > Install Pack…: into the front project, after a person reads and confirms the plan in the app; all or nothing; agents join stopped, routines disarmed, connector env and header values never taken, files copied not linked, one line in the configuration change log; no control API route, no uninstall — a pack is removed by hand, entry by entry) | `Services/Projects/PackInstallPlan.swift`, `ViewModels/ProjectSession+PackInstall.swift`, `Views/PackInstallSheet.swift` | `Services/Projects/PackInstallPlanTests.swift` |
| [~] | Agent catalog UI | `Views/Settings/AgentCatalogView.swift` | — |
| [~] | Template editor UI | `Views/Settings/AgentCatalogView.swift` | — |
| [x] | Multi-project support (recent projects, switching) | `Services/Projects/ProjectStore.swift` | `Services/Projects/ProjectStoreTests.swift` |
| [x] | Several projects in one folder (a named project's root is `<folder>/.kiteloop/projects/<name>`, holding its own team, backlog, autopilot, routines and pin; its child processes, git and the folder's own files are the folder's; its branches and refs are `kiteloop-<name>/…`; the + menu's New Project in &lt;folder&gt;… and `POST /v1/projects/open` with `name` — ADR-0006) | `Models/Foundation/ProjectFolder.swift`, `Services/Foundation/SubprocessOutput.swift` | `Models/Foundation/ProjectFolderTests.swift`, `Services/Control/KiteloopControlServerProjectsOpenTests.swift` |
| [~] | Per-agent effort level | `Models/Agents/Agent.swift` | — |
| [~] | Per-agent max budget USD | `Models/Agents/Agent.swift` | — |

---

## CLI parity

### CLAUDE.md & Context

| Status | Feature | Source | Test |
|--------|---------|--------|------|
| [~] | CLAUDE.md auto-loading (global + project + .claude/) | `Services/Memory/MemoryManager.swift` | — |
| [~] | Extended thinking support (`--thinking`, `--thinking-budget`) | `Runtime/ClaudeCodeCLIRuntime.swift` | — |

### Hooks

| Status | Feature | Source | Test |
|--------|---------|--------|------|
| [~] | Hook configuration UI | `Views/Settings/HookConfigView.swift` | — |
| [~] | Read/write `.claude/settings.json` hooks section | `Views/Settings/HookConfigView.swift` | — |

### MCP Server Management

| Status | Feature | Source | Test |
|--------|---------|--------|------|
| [~] | MCP server config UI (add/remove/edit servers) | `Views/Settings/MCPServerConfigView.swift` | — |
| [~] | Read/write `.claude/settings.json` mcpServers section | `Views/Settings/MCPServerConfigView.swift` | — |

### Plugin Management

| Status | Feature | Source | Test |
|--------|---------|--------|------|
| [~] | Plugin scanner (discover installed from ~/.claude/plugins/cache) | `Views/Settings/PluginManagerView.swift` | — |
| [~] | Plugin install (invoke claude CLI) | `Views/Settings/PluginManagerView.swift` | — |
| [~] | Plugin remove (delete from cache) | `Views/Settings/PluginManagerView.swift` | — |

### Git Integration

| Status | Feature | Source | Test |
|--------|---------|--------|------|
| [~] | Git status panel (branch, working tree, recent commits) | `Views/Settings/GitIntegrationView.swift` | — |

### Prompt Caching

| Status | Feature | Source | Test |
|--------|---------|--------|------|
| [~] | Cache metrics in stream events (creation/read tokens) | `Models/Chat/StreamEvent.swift` | — |
| [~] | Cache hit rate display in /context and /cost | `ViewModels/ChatViewModel.swift` | — |

### Task Tracking

| Status | Feature | Source | Test |
|--------|---------|--------|------|
| [~] | AgentTask model (parsed from tool calls) | `Models/Backlog/AgentTask.swift` | — |
| [~] | Task panel view (progress display) | `Views/Tasks/AgentTaskPanelView.swift` | — |
| [~] | TaskCreate/TaskUpdate tool interception | `ViewModels/ChatViewModel.swift` | — |

### Session Branching

| Status | Feature | Source | Test |
|--------|---------|--------|------|
| [~] | ConversationTree model (branches, switch, rollback) | `Models/Chat/ConversationTree.swift` | — |
| [~] | /branch command (create/list/switch/delete) | `ViewModels/ChatViewModel.swift` | — |
| [~] | Branch indicator views | `Views/Chat/BranchIndicatorView.swift` | — |

### Web Preview & Agent Vision

| Status | Feature | Source | Test |
|--------|---------|--------|------|
| [~] | Web preview pane (control bar, back/forward/reload, trusted/external mode picker, pop-out window) | `Views/WebPreview/WebPreviewPanel.swift`, `Views/WebPreview/WebView.swift` | `WebPreviewUITests.swift` |
| [x] | Navigation policy gate (trusted = local-only; external = user nav allowed, agent nav needs allowlist or confirmation) | `Models/Settings/WebNavigationPolicy.swift` | `Models/Settings/WebNavigationPolicyTests.swift` |
| [x] | `web_navigate` tool (loads a URL, gated by navigation policy) | `Runtime/KiteloopToolSchemas.swift`, `ViewModels/WebPreviewViewModel.swift` | `ViewModels/WebNavigateToolTests.swift` |
| [x] | `web_screenshot` tool (PNG capture, disk retention with pruning, one-way send to the current agent) | `Runtime/KiteloopToolSchemas.swift`, `ViewModels/WebPreviewViewModel.swift` | `ViewModels/WebScreenshotToolTests.swift` |
| [x] | `web_read_text` / `web_inspect_head` tools (page text and head metadata, fenced and defused as untrusted content) | `Runtime/KiteloopToolSchemas.swift`, `ViewModels/WebPreviewViewModel.swift` | `ViewModels/WebReadToolTests.swift` |
| [x] | `web_list_elements` tool (interactive-element inventory addressed by stable refs) | `Runtime/KiteloopToolSchemas.swift`, `ViewModels/WebPreviewViewModel.swift` | `ViewModels/WebListElementsToolTests.swift` |
| [x] | `web_click` tool (click an element by ref, gated by navigation policy on same-page nav effects) | `Runtime/KiteloopToolSchemas.swift`, `ViewModels/WebPreviewViewModel.swift` | `ViewModels/WebClickToolTests.swift` |
| [x] | `web_type` tool (type into an input/textarea/contenteditable by ref) | `Runtime/KiteloopToolSchemas.swift`, `ViewModels/WebPreviewViewModel.swift` | `ViewModels/WebTypeToolTests.swift` |
| [x] | `web_scroll` tool (scroll the pane by direction or bring an element ref into view) | `Runtime/KiteloopToolSchemas.swift`, `ViewModels/WebPreviewViewModel.swift` | `ViewModels/WebScrollToolTests.swift` |
| [x] | Preview-target bridge (which agent's tool calls drive the pane) | `ViewModels/WebPreviewViewModel.swift` | `ViewModels/WebPreviewTargetBridgeTests.swift` |

---

## Team deployment

| Status | Feature | Source | Test |
|--------|---------|--------|------|
| [x] | Claude Code version detection + pinning | `Services/Agents/ClaudeVersionManager.swift` | `Services/Agents/ClaudeVersionManagerTests.swift` |
| [~] | Bedrock config support | `Models/Settings/KiteloopProject.swift` | — |
| [x] | Per-item git worktree isolation ([model](worktree-isolation.md)) | `Services/Git/WorktreeSession.swift`, `Services/Git/WorktreeManager.swift` | `Services/Git/WorktreeSessionTests.swift`, `Services/Git/WorktreeManagerTests.swift` |
| [x] | Items across companion repositories: one branch name, one verify, all-or-nothing landing ([ADR-0005](adr/0005-multi-repository-items.md)) | `Services/Git/CompanionCheckouts.swift`, `Services/Git/CompanionMerge.swift` | `Services/Git/CompanionCheckoutsTests.swift`, `Services/Git/CompanionMergeTests.swift`, `Services/Git/WorktreeSessionCompanionTests.swift` |
| [~] | Shared team templates (`.kiteloop/team.json`) | `Services/Projects/TeamConfigManager.swift` | — |
| [x] | Bundled sample project ("Try a Sample Project" — a groomed demo backlog with worker/reviewer pre-assigned) | `Services/Projects/SampleProjectService.swift` | `Services/Projects/SampleProjectServiceTests.swift` |
| [x] | In-app updates (Sparkle: **Check for Updates…** in the app menu and a scheduled check while the app runs, against the appcast at `SUFeedURL`; a newer version is downloaded, its EdDSA signature verified, installed and relaunched — the relaunch goes through the same quit prompt as Cmd-Q, so runs in flight are asked about; App Preferences switches automatic checking and automatic download; Debug builds and test hosts do not update themselves) | `Services/Foundation/SoftwareUpdater.swift`, `Services/Foundation/LegacyUpdatePreferences.swift`, `Info.plist` | `Services/Foundation/SoftwareUpdaterTests.swift`, `Services/Foundation/LegacyUpdatePreferencesTests.swift` |
| [ ] | MDM / internal distribution | — | — |

---

## Autonomous Loop: Backlog Runner & Control API

The unattended run loop `CLAUDE.md`'s Autonomy section describes: a worker/reviewer
cycle over `ready` backlog items, gated at pickup and at done, driven and observed
through the local control API.

### Run Loop

| Status | Feature | Source | Test |
|--------|---------|--------|------|
| [x] | Worker/reviewer autopilot over `ready` backlog items (run graph, retries, review rounds) | `Services/Autopilot/BacklogAutopilot.swift` | `Services/Autopilot/BacklogAutopilotBusyStateTests.swift`, `Services/Autopilot/BacklogAutopilotReviewRoundsTests.swift` |
| [x] | Coordinator queue refill (drafts items when a project's queue runs dry, gated the same way a human-groomed item is; a drafted item is always born `later`, even under an epic named Now) | `Services/Coordinator/CoordinatorQueueRefill.swift` | `Services/Coordinator/CoordinatorQueueRefillTests.swift` |
| [x] | Refill pass files signal-drafted items too — a flaky test, a test the newest recorded suite row names as failing or hung, a hotspot or an escaped defect the repo's own instruments found, gated and filed the same way a model draft is | `Services/Coordinator/CoordinatorQueueRefill.swift`, `Services/Coordinator/SignalDrafting.swift`, `Services/Coordinator/SuiteFailureReader.swift` | `Services/Coordinator/CoordinatorQueueRefillSignalDraftingTests.swift` |
| [x] | Coordinator blocked-item triage (retries/escalates/retires a stuck item on a lifetime ceiling) | `Services/Coordinator/CoordinatorBlockedTriage.swift` | `Services/Coordinator/CoordinatorBlockedTriageTests.swift` |
| [x] | Pull request opened for a finished run (`openPullRequest`), skipped rather than failed when a remote, `gh`, or its login is missing | `Services/Git/PullRequestPublisher.swift` | `Services/Git/PullRequestPublisherTests.swift` |
| [x] | Pull request checks followed to green, handing a failing check back to the worker for a bounded number of fix rounds before the human gate opens | `Services/Git/PullRequestChecks.swift` | `Services/Git/PullRequestChecksTests.swift`, `Services/Git/PullRequestChecksAutopilotTests.swift` |
| [x] | One pass over a pull request's review threads — each fixed or answered before the human is summoned | `Services/Git/PullRequestComments.swift` | `Services/Git/PullRequestCommentsTests.swift` |
| [x] | Autonomous scheduling loop (the timer that looks on a cadence, at launch and when a run finishes; the kill switch that arms it) | `Services/Coordinator/CoordinatorRunScheduler.swift` | `Services/Coordinator/CoordinatorRunSchedulerTests.swift` |
| [x] | The start decision itself (which project and which item, or a hold saying why nothing started) | `Services/Autopilot/RunScheduling.swift` | `Services/Autopilot/RunSchedulingTests.swift` |
| [x] | Runs at once (how many runs the fleet may have in flight across projects — clamped to its range, persisted, read back at launch) | `Services/Coordinator/CoordinatorRunScheduler.swift` | `Services/Coordinator/CoordinatorRunSchedulerTests.swift` |
| [x] | Per-project holds on repeated failed runs, expiring when that project's queue changes rather than on a timer | `Services/Autopilot/RunScheduling.swift`, `Services/Coordinator/CoordinatorRunScheduler.swift` | `Services/Autopilot/RunSchedulingTests.swift`, `Services/Coordinator/CoordinatorRunSchedulerTests.swift` |
| [x] | Durable start log (every start and finish appended, read back at launch with an unfinished start as `interrupted`, compacted to its count and age bounds) | `Services/Coordinator/CoordinatorRunScheduler.swift` | `Services/Coordinator/CoordinatorRunSchedulerTests.swift` |
| [x] | Draft, approve, send: an agent's always-ask rules stop the matching call on a card in every permission mode (refused where nobody attends), and the card's text fields can be reworded before allowing — what runs is what was sent | `Services/Agents/PermissionCards.swift`, `Runtime/ClaudeCodeCLIRuntime.swift`, `Views/Chat/PermissionCard.swift` | `Services/Agents/PermissionCardsTests.swift`, `Runtime/ClaudeCodeCLIRuntimeScopeTests.swift`, `Views/PermissionCardTests.swift` |
| [x] | A question a chat ends on survives a restart (`ask_human` and the model's choices): still open, still waiting on you, answered by saying the answer to the resumed conversation | `Services/Autopilot/CarriedQuestions.swift`, `ViewModels/ChatViewModel.swift` | `Services/Autopilot/CarriedQuestionsTests.swift`, `ViewModels/ChatViewModelCarriedQuestionTests.swift` |
| [x] | A project's pinned document (a project setting and `POST /v1/projects/pin`; listed with the project and shown first on the phone) | `Models/Settings/KiteloopProject.swift`, `Services/Control/KiteloopControlServer.swift` | `Services/Control/KiteloopControlServerHireAgentTests.swift` |
| [x] | Routines: a prompt sent to one agent on a schedule (a time of day or an interval within hours, on chosen weekdays), kept in `~/.kiteloop/routines.json` with a ledger of every firing | `Models/Routines/Routine.swift`, `Services/Routines/RoutineStore.swift` | `Services/Routines/RoutineStoreTests.swift` |
| [x] | What a routine owes (a daily one missed while the Mac slept runs late; a missed poll lapses when the next would have come; nothing from before it was armed) | `Services/Routines/RoutineSchedule.swift` | `Services/Routines/RoutineScheduleTests.swift` |
| [x] | The routine loop (one sleep to the next occurrence; a check that can skip the turn, or be sent as the message with no turn (`send: check`); a quiet stretch after it says something (`quietFor`); the daily budget refuses a scheduled turn and is charged for it; an unreachable agent leaves the occurrence waiting until its project opens; Run now) | `Services/Routines/RoutineRunner.swift` | `Services/Routines/RoutineRunnerTests.swift` |
| [x] | A routine fired by a changed folder (`watch`: a folder inside the project, never one a `..` or a symbolic link takes outside it; a change made during a routine's turn in the project fires nothing) | `Services/Routines/WatchedFolder.swift`, `Services/Routines/RoutineRunner.swift` | `Services/Routines/WatchedFolderTests.swift`, `Services/Routines/RoutineRunnerTests.swift` |
| [x] | A project's Routines page (a card per routine: arming switch, its trigger in words — a schedule, an event or a watched folder — its own budget when it has one, next run, last outcome, recent runs, Run Now; make, edit and delete one in a sheet that sets the trigger's kind and its fields, a fresh chat or the open one, and the routine's budget, refuses an unknown event kind, a folder outside the project and a ceiling not above zero by the checks the control API makes, and names the webhooks that fire the routine, never a secret) | `Views/Routines/RoutinesView.swift`, `Views/Routines/RoutineCard.swift`, `Views/Routines/RoutineEditorSheet.swift`, `Services/Routines/RoutineDraft.swift` | `Views/RoutinesViewTests.swift`, `Services/Routines/RoutineDraftTests.swift` |
| [x] | Routines over the control API (`/v1/routines`: list, put, delete, run now, the ledger) | `Services/Control/RoutineEndpoints.swift` | `Services/Control/KiteloopControlServerRoutinesTests.swift` |
| [x] | A webhook delivery waits for its routine's turn (kept on disk first; sent when the agent can be reached; every delivery waiting is answered by one turn; one its sender repeats is taken once) | `Services/Routines/RoutineInbox.swift`, `Services/Routines/RoutineRunner+Waiting.swift` | `Services/Routines/RoutineInboxTests.swift`, `Services/Routines/RoutineRunnerTests.swift` |
| [x] | Follow-ups: an agent asks, inside a routine's turn, to be sent a note later (`follow_up`; the routine's own — sent only while it is armed, under its budgets, charged to it; kept across a relaunch; listed on the routine's card and taken back there or over the API) | `Services/Routines/RoutineInbox.swift`, `Services/Routines/RoutineRunner+Waiting.swift`, `Runtime/KiteloopToolSchemas.swift` | `Services/Routines/RoutineInboxTests.swift`, `Services/Routines/RoutineRunnerTests.swift`, `Services/Control/KiteloopControlServerRoutinesTests.swift` |
| [x] | One day's change to a routine, and a limit on lateness (`dates` on the trigger: a date moved to another time, added, or set `off`; `within`: an occurrence found later than that many minutes is skipped, recorded and pushed) | `Services/Routines/RoutineSchedule.swift`, `Services/Routines/RoutineRunner.swift` | `Services/Routines/RoutineScheduleTests.swift`, `Services/Routines/RoutineRunnerTests.swift` |
| [x] | What the person is told of a routine's firing (a push titled with the routine's name that carries the run, so the phone opens that run's reply; a failed, late-skipped, refused or queued scheduled occurrence is pushed too; a turn that said nothing is sent once more and then recorded `failed`; each run records what became of its push) | `Services/Routines/RoutineNotice.swift`, `Services/Routines/RoutineRunner.swift`, `Services/Control/PushRelay.swift` | `Services/Routines/RoutineNoticeTests.swift`, `Services/Routines/RoutineRunnerTests.swift`, `Services/Control/PushRelayTests.swift` |
| [x] | Quiet runs and the daily digest (a routine's `notify`: every run, only a run with something to report, or once a day in a digest at the time set in Settings) and what a fresh chat is told the routine already reported | `Services/Routines/RoutineReports.swift`, `Services/Routines/RoutineRunner.swift` | `Services/Routines/RoutineReportsTests.swift`, `Services/Routines/RoutineRunnerTests.swift` |
| [x] | Project Overview: the page a project opens to — what waits on you (alarms to acknowledge, questions, approvals), each agent with the routines it carries, when each next falls and how it last went (an agent with none is on call), the last thing each routine or script said, and the backlog's open work where the project keeps one; every card leads to the page that deals with it | `Services/Routines/ProjectOverview.swift`, `Views/ProjectOverviewView.swift`, `Views/MainWindow.swift`, `Views/Sidebar/KiteloopSidebar.swift`, `Services/Control/NoticeCenter.swift` | `Services/Routines/ProjectOverviewTests.swift`, `Views/ProjectOverviewViewTests.swift` |
| [x] | To-dos: the person's own list per project — what no agent can do for them — kept in `.kiteloop/todos.md`, added and ticked on the project's Overview, by an agent or another app over `GET`/`POST /v1/todos`, once, by a date or repeating (`daily`, `weekly:…`, `monthly:…,last`). One that is due is a row of the one waiting list (drawer, menu bar, `GET /v1/attention`, the phone's Waiting tab, where it is ticked), beside an unacknowledged alarm, and is named in a push each morning at the digest's time. `GET /v1/overview` is a project's Overview in one read. A routine's trigger takes `monthly` days | `Services/Routines/Todo.swift`, `Services/Routines/TodoStore.swift`, `Services/Routines/TodoBoard.swift`, `Services/Routines/TodoNagger.swift`, `Services/Control/TodoEndpoints.swift` | `Services/Routines/TodoTests.swift`, `Services/Routines/MonthlyScheduleTests.swift`, `Services/Control/KiteloopControlServerTodosTests.swift` |
| [x] | Numbers: what a project measures itself by — stars, visits, followers — kept as readings in `.kiteloop/numbers.jsonl`, written by a routine's check or over `POST /v1/numbers`, with a label, a goal and a floor in `.kiteloop/numbers.json`. The project's Overview shows each with its move over the week and a line of the past days, `GET /v1/numbers` and the overview list them, and crossing the goal or the floor sends one notice | `Services/Routines/ProjectNumbers.swift`, `Services/Control/TodoRoute.swift`, `Services/Control/TodoEndpoints.swift` | `Services/Routines/ProjectNumbersTests.swift`, `Services/Control/KiteloopControlServerTodosTests.swift` |
| [x] | Notices: telling the person something with no agent's turn (`POST /v1/notify`: a Mac banner and a push to every paired phone, at an urgency — normal, time-sensitive, or an alarm that waits to be acknowledged and can be pushed again until it is; every notice, a routine's firing included, is kept in `~/.kiteloop/notices.jsonl` and listed by `GET /v1/notices`; acknowledging is a human gate) | `Models/Routines/Notice.swift`, `Services/Routines/NoticeLog.swift`, `Services/Control/NoticeCenter.swift`, `Services/Control/NoticeEndpoints.swift`, `Services/Control/NoticeRoute.swift`, `Services/Push/APNs.swift` | `Services/Routines/NoticeTests.swift`, `Services/Control/NoticeCenterTests.swift`, `Services/Control/PushRelayTests.swift`, `Services/Push/APNsTests.swift` |
| [x] | A routine's urgency and reminders, and sending only what changed (`urgency`, `remind`; `whenChanged`: a check that prints no line it did not print last time skips the run, so a list that only got shorter says nothing; the editor's Start from fills in a pull-request watch over the repositories named; a routines file edited by hand is taken up without a relaunch) | `Models/Routines/Routine.swift`, `Services/Routines/RoutineStarter.swift`, `Services/Routines/RoutineDraft.swift`, `Services/Routines/RoutineRunner.swift`, `Views/Routines/RoutineEditorSheet.swift` | `Services/Routines/RoutineStarterTests.swift`, `Services/Routines/RoutineRunnerChangeTests.swift` |
| [x] | Keeping the Mac awake (Settings → General → Sleep: never, while a routine is armed, or always — the idle-sleep hold `caffeinate -i` takes, held by the app itself) | `Services/Settings/KeepAwake.swift`, `Services/Routines/WakeHold.swift`, `Views/Settings/AppPreferencesView.swift` | `Services/Routines/NoticeTests.swift`, `Services/Control/NoticeCenterTests.swift` |
| [x] | Rehearsing a routine (whether it would send now, why not, its check's output and the text its agent would get; nothing sent; `POST /v1/routines/{id}/rehearse` and the card's menu) | `Services/Routines/RoutineRunner+Waiting.swift`, `Views/Routines/RoutineRehearsalSheet.swift` | `Services/Routines/RoutineRunnerTests.swift`, `Views/RoutinesViewTests.swift` |
| [x] | Daily spend ceiling, portfolio-wide and per-project (refuses an autonomous start, never a human one) | `Services/Metrics/DailyBudget.swift` | `Services/Metrics/DailyBudgetTests.swift` |
| [x] | Fleet quiesce (holds every project's queue and gates new starts; a quit waits out the drain and is called off by a resume) | `Services/Coordinator/FleetQuiesceControl.swift` | `Services/Coordinator/FleetQuiesceControlTests.swift` |
| [x] | Autonomy dial (`off` / `propose` / `land`: `propose` parks a review-passed run at the human gate, `land` approves and merges it; one control over the three deprecated switches) | `Services/Autopilot/BacklogAutopilot.swift`, `Views/Settings/AutopilotRunSettingsForm.swift` | `Services/Control/KiteloopControlServerAutopilotTests.swift` |
| [x] | `approvalGate` on `GET`/`PUT /v1/autopilot` (one value — `propose` or `land` — for what happens to a review-passed run; the two switches it replaced map onto it) | `Services/Autopilot/BacklogAutopilot.swift` | `Services/Control/KiteloopControlServerAutopilotTests.swift` |
| [x] | Derived run timeouts and worker turn budget (worker deadline p95 × 1.5, floor 15 min, cap 60, default 20; merge gate default 30 min; worker turns floor 50, cap 150 — read off the project's landed runs, not set by hand) | `Services/Autopilot/RunTimeouts.swift` | `Services/Autopilot/RunTimeoutsTests.swift` |
| [x] | Worktrees (every checkout git has for a project, Kiteloop's own and hand-made, each with where it stands — the project's own, in use by a run, kept with what removing it would lose, or removable; one is removed, or every removable one, each read again as it is taken, nothing forced and no branch deleted; the backlog's own checkout is always kept) — the sheet from a project's autopilot settings, and `GET /v1/worktrees`, `POST /v1/worktrees/remove`, `POST /v1/worktrees/prune` | `Services/Git/WorktreeInventory.swift`, `Services/Control/WorktreeEndpoints.swift`, `Views/Settings/WorktreesSheet.swift` | `Services/Git/WorktreeInventoryTests.swift`, `Services/Control/KiteloopControlServerWorktreesTests.swift`, `Views/WorktreesSheetTests.swift` |
| [x] | Autonomy arming (a switch that would arm unattended work or grooming against no ceiling is refused, naming what is missing — the panel's toggles and the `PUT` handlers both ask here) | `Services/Coordinator/AutonomyArming.swift` | `Services/Coordinator/AutonomyArmingTests.swift` |
| [x] | Trust ladder (five rungs — by hand, projects that can run, grooming, and up — each met or not by the switches, gates and holds that already exist, with the control that advances the first unmet one) | `Services/Coordinator/AutonomyLadder.swift` | `Services/Coordinator/AutonomyLadderTests.swift` |

### Pickup Gates

| Status | Feature | Source | Test |
|--------|---------|--------|------|
| [x] | Definition-of-Ready (groomed What/How/Validation, a `verify:` command, size ≤ M, `needs:<id>` done) | `Services/Backlog/DefinitionOfReady.swift` | `Services/Backlog/DefinitionOfReadyTests.swift` |
| [x] | Grounding check (refuses a draft whose backticked paths/symbols, or `verify:` command, name nothing in the repo) | `Services/Backlog/GroundingCheck.swift` | `Services/Backlog/GroundingCheckTests.swift`, `Services/Backlog/GroundingCheckHardeningTests.swift` |
| [x] | Grooming correction (a grooming the grounding check refuses goes back to the groomer with the refusal to reword, for a bounded number of rounds; one still refused is not written) | `Services/Autopilot/GroomingCorrection.swift`, `Services/Backlog/BacklogGroomer.swift` | `Services/Autopilot/GroomingCorrectionTests.swift`, `Services/Backlog/BacklogGroomerTests.swift` |
| [x] | Retry ceiling (bounds no-work attempts on an item across runs, not per run) | `Services/Autopilot/RetryCeiling.swift` | `Services/Autopilot/RetryCeilingTests.swift` |

### Done Gates

| Status | Feature | Source | Test |
|--------|---------|--------|------|
| [x] | Run work evidence (whether a finished run left a branch and a non-empty diff behind, read from git) | `Services/Autopilot/RunWorkEvidence.swift` | `Services/Autopilot/RunWorkEvidenceTests.swift` |
| [x] | Empty-diff handoff (tells the worker, before handoff, that it changed nothing) | `Services/Autopilot/EmptyDiffHandoff.swift` | `Services/Autopilot/EmptyDiffHandoffTests.swift` |
| [x] | Diff rules (an unrelated item touching `docs/suite-status.md` blocks; an undocumented behaviour change is advisory) | `Services/Autopilot/DiffRules.swift` | `Services/Autopilot/DiffRulesTests.swift` |
| [x] | Review findings (blocking vs. advisory verdict routing, lenient on anything unreadable) | `Services/Autopilot/ReviewFindings.swift` | `Services/Autopilot/ReviewFindingsTests.swift` |

### Control API

| Status | Feature | Source | Test |
|--------|---------|--------|------|
| [x] | Control server (loopback HTTP, bearer-token auth; in-process and socket transports answer alike) | `Services/Control/KiteloopControlServer.swift` | `Services/Control/KiteloopControlServerInProcessTests.swift`, `Services/Control/KiteloopControlServerAuthTests.swift` |
| [x] | Routing table (every documented endpoint resolves to the handler it names) | `Services/Control/ControlRouter.swift` | `Services/Control/ControlRouterTests.swift` |
| [x] | OpenAPI document, generated from the routing table rather than written alongside it | `Services/Control/ControlAPISpec.swift` | `Services/Control/ControlAPISpecDocumentTests.swift` |
| [x] | Durable run records (survive an app restart; a run in flight at kill time answers `interrupted`) | `Services/Autopilot/RunRecordStore.swift` | `Services/Autopilot/RunRecordStoreTests.swift` |
| [x] | `POST /v1/backlog/land` (merges a done item's branch that never landed; a human-gate endpoint beside the two approve endpoints, 403 for the operator token) | `Services/Control/ControlRouter.swift`, `Services/Control/KiteloopControlServer.swift` | `Services/Control/KiteloopControlServerBacklogApproveTests.swift`, `Services/Control/KiteloopControlServerAuthTests.swift` |
| [x] | Marking an item built outside a run done (`"builtOutsideARun": true` with a reason on `POST /v1/backlog/approve`; from draft, ready or blocked, merges nothing, runs no verify, refused over an unmerged branch) | `Services/Control/DoneOutsideARun.swift`, `Services/Control/KiteloopControlServer.swift` | `Services/Control/DoneOutsideARunTests.swift`, `Services/Control/KiteloopControlServerBacklogApproveTests.swift` |
| [x] | A second `POST /v1/runs` while the project's first start is still in its pickup checks is refused at once (409, naming the first start's items) | `Services/Control/StartsInChecks.swift`, `Services/Control/KiteloopControlServer.swift` | `Services/Control/StartsInChecksTests.swift`, `Services/Control/KiteloopControlServerStartRunTests.swift` |
| [x] | Outcomes (`/v1/outcomes`): hypotheses, deliverables, test cases and metrics above the backlog, with a roll-up of the items serving each; append-only evidence; a test case's and a metric's status computed from it; a hypothesis's or deliverable's moved only by an approved proposal (a human gate); `positiveWhen` locked once a hypothesis leaves open; kept in `.kiteloop/outcomes.json` with a change feed in `.kiteloop/outcomes-history.jsonl` | `Services/Outcomes/OutcomeBook.swift`, `Services/Outcomes/OutcomeStatus.swift`, `Services/Outcomes/OutcomeStore.swift`, `Services/Control/OutcomeRoute.swift`, `Services/Control/KiteloopControlServer+Outcomes.swift` | `Services/Outcomes/OutcomeBookTests.swift`, `Services/Outcomes/OutcomeStatusTests.swift`, `Services/Outcomes/OutcomeStoreTests.swift`, `Services/Outcomes/OutcomeReportTests.swift`, `Services/Control/KiteloopControlServerOutcomesTests.swift` |
| [x] | Outcomes from inside a run: `set_outcome` files a proposal tagged with the run and its item, `list_outcomes` reads them; the reviewer is handed the run's proposals; a run the review gate lands approves them, a blocked or cancelled one rejects them | `Services/Outcomes/OutcomeRunTools.swift`, `Runtime/KiteloopToolSchemas.swift`, `ViewModels/ChatViewModel.swift`, `Services/Autopilot/BacklogAutopilot.swift` | `Services/Outcomes/OutcomeRunToolsTests.swift` |
| [x] | The Outcomes page beside the Backlog: outcomes by kind with their status as a word and a colour, a test-case grid, metric readings charted against the target, deliverable steps and due date, the latest changes, and the pending proposals with Approve and Reject | `Views/Backlog/OutcomesView.swift`, `Views/Backlog/OutcomeCards.swift`, `ViewModels/OutcomesViewModel.swift` | `ViewModels/OutcomesViewModelTests.swift` |
| [x] | Job items (`flow:job`): one shell command run as a detached, supervised process at the project root instead of an agent's turn — read from the committed detail file's `run:`, one per project in a slot of its own, started on its own at `land` and by a person below it, the disk floor checked first; log and state under `.kiteloop/jobs/<item>/`; exit 0 runs the verify and commits only the `commit:` paths, anything else blocks the item with the log tail; a relaunch reattaches by pid and start time, or finishes from the recorded exit, or marks it lost | `Services/Autopilot/JobRunner.swift`, `Services/Autopilot/Jobs/JobProcess.swift`, `Services/Autopilot/Jobs/JobRepository.swift`, `Services/Autopilot/Jobs/JobSupervision.swift`, `Services/Autopilot/Jobs/JobState.swift` | `Services/Autopilot/JobRunnerTests.swift`, `Services/Autopilot/JobSupervisionTests.swift`, `Models/Backlog/JobItemTests.swift` |
| [x] | Jobs over the control API: `GET /v1/jobs`, `POST /v1/jobs/start` (a human gate), `POST /v1/jobs/cancel`; and `POST /v1/backlog/items` files a `flow:job` draft from a `job` object | `Services/Control/JobRoute.swift`, `Services/Control/KiteloopControlServer+Jobs.swift`, `Services/Control/KiteloopControlServer+BacklogFiling.swift` | `Services/Control/KiteloopControlServerJobsTests.swift` |

---

## Phone Pairing

Pairing a phone to a Mac's control server: a QR sheet in Settings, the
addresses it offers, and a check that something is actually listening before
the phone scans.

| Status | Feature | Source | Test |
|--------|---------|--------|------|
| [~] | Pairing sheet (`kiteloop://connect?base=…&code=…` QR with a one-time code, network picker, reachability banner, Allow / Don't Allow for the device that sent the code) | `Views/Settings/AppPreferencesView.swift` | — |
| [x] | Pairing requests (a code only asks; the token is issued on the person's Allow, and a code two devices sent pairs neither) | `Services/Control/PairingRequests.swift` | `Services/Control/PairingRequestsTests.swift` |
| [x] | Pairing address candidates (tailnet vs. LAN classification, phone-facing label) | `Services/Control/PairingAddresses.swift` | `Services/Control/PairingAddressesTests.swift` |
| [x] | Pre-scan reachability probe (races an unauthenticated `/health` check against a timeout) | `Services/Control/PairingReachabilityProbe.swift` | `Services/Control/PairingReachabilityProbeTests.swift` |
| [x] | Reachability banner text (`.unreachable` names the toggle or the forwarder script depending on whether the server is running) | `Services/Control/PairingRemedy.swift` | `Services/Control/PairingRemedyTests.swift` |

---

## Phone Companion

`KiteloopMobile`, the iOS app that pairs to a Mac's control server and drives
it remotely: connect and scan, two tabs (Projects and Fleet), and the approval
gate. `KiteloopMobileTests` (`KiteloopMobile/Tests/`, five files) runs on a
simulator with the command under "Before you open a pull request" in
`CONTRIBUTING.md`; no standing check runs it, so the rows below are what is
covered.

| Status | Feature | Source | Test |
|--------|---------|--------|------|
| [~] | Connect flow and QR scan (paste or scan a `kiteloop://connect?…` URL) | `Sources/Views/ConnectView.swift`, `Sources/Views/ScannerView.swift` | — |
| [~] | Bearer token storage (Keychain) | `Sources/Services/Keychain.swift` | — |
| [x] | Connection gate (`configured` is true only once both base URL and token are set) | `Sources/Services/ConnectionStore.swift` | `Tests/ConnectionStoreTests.swift` |
| [x] | Control API query-string building (percent-encoding, param joining) | `Sources/Services/ControlClient.swift` | `Tests/ControlClientTests.swift` |
| [~] | Control API transport (requests, SSE event stream) | `Sources/Services/ControlClient.swift` | — |
| [~] | Tolerant decoding of control API responses | `Sources/Models/ControlModels.swift` | — |
| [x] | The gate as a step on the phone: a verifying gate is shown as such and not as waiting on you; a refused gate carries its reason | `Sources/Models/ControlModels.swift`, `Sources/Views/ProjectView.swift` | `Tests/ControlModelsTests.swift` |
| [x] | Refresh state: whether to wait or pull, and what failed (unreachable Mac, rejected token, older Mac, server error) with the fix | `Sources/Models/RefreshState.swift`, `Sources/Views/RefreshStatusBar.swift` | `Tests/RefreshStateTests.swift` |
| [~] | Status card: state pill, item in flight, phase rail, spend against cap, the one lever | `Sources/Views/StatusCard.swift` | — |
| [x] | Home tab: every project open on the Mac in its tab order, each with how many things wait on you and its agents — working now, or the routine each runs next; a project opens its page, an agent its chat | `Sources/ViewModels/HomeViewModel.swift`, `Sources/Views/HomeView.swift`, `Sources/Models/OverviewModels.swift` | `Tests/OverviewTests.swift` |
| [~] | Home Screen widget (small and medium): how many things wait on you and each project's agents, written by the Home tab each time it refreshes, so as fresh as the app's last open | `Shared/HomeSnapshot.swift`, `Widgets/HomeWidget.swift` | `Tests/OverviewTests.swift` |
| [x] | Project page, in the order of the Mac's Overview: what waits on you, your to-dos (add and tick), the agents with what each does next, the latest messages; the autopilot's card, gate and queue only for a project that runs its backlog unattended or has work there; hiring an agent with a name, a model and what it is for | `Sources/ViewModels/ProjectViewModel.swift`, `Sources/Views/ProjectView.swift`, `Sources/Views/HireAgentSheet.swift` | `Tests/ProjectStateTests.swift`, `Tests/OverviewTests.swift` |
| [~] | Approval gates surfaced per project | `Sources/ViewModels/NowViewModel.swift` | — |
| [~] | Queue list (backlog items, pushed from the project): now items first under their own header, each tagged with its epic, and a swipe that flips an item's lane through `POST /v1/backlog/lane` | `Sources/ViewModels/QueueViewModel.swift`, `Sources/Views/QueueListView.swift` | — |
| [~] | Agent conversation as prose, tool calls one line each, spinner while the agent works | `Sources/ViewModels/AgentsViewModel.swift`, `Sources/Views/ChatView.swift` | — |
| [x] | Routines (pushed from the project): each routine's trigger in words, next run and last outcome; one routine's page arms or disarms it — sent back whole so its check and budget are kept — sends its prompt now after a confirmation, rehearses it (the verdict, the check's output and the text the agent would get), chooses when its runs are announced, lists the follow-ups its agent set with a swipe to cancel, and lists its recent firings; a Digest page holds every reply kept for the daily digest in full | `Sources/Models/RoutineModels.swift`, `Sources/ViewModels/RoutinesViewModel.swift`, `Sources/Views/RoutinesView.swift`, `Sources/Views/RoutineExtras.swift` | `Tests/RoutineModelsTests.swift`, `Tests/RoutineExtrasTests.swift` |
| [x] | Waiting tab: the Mac's waiting list for every open project in one place, with a badge — an agent's card opens its chat, an item at its gate opens its project, a settings change is approved or declined in place; memory proposals from every project are approved or rejected there; items gone quiet are folded away and left off the badge | `Sources/Models/WaitingModels.swift`, `Sources/ViewModels/WaitingViewModel.swift`, `Sources/Views/WaitingView.swift` | `Tests/WaitingTests.swift` |
| [x] | Inbox tab: what the Mac told you, newest first, with a badge for alarms nobody acknowledged; an alarm is acknowledged from the button under its notification, from the Inbox or from a routine run's sheet; a notice with no chat opens here from its notification | `Sources/Models/NoticeModels.swift`, `Sources/ViewModels/NoticesViewModel.swift`, `Sources/Views/InboxView.swift`, `Sources/Services/PushRegistration.swift` | `Tests/NoticeTests.swift`, `Tests/PushRegistrationTests.swift` |
| [x] | Making and rewording a routine from the phone (name, agent, prompt, a daily time and days, when to be told, urgency and reminders; what the form has no field for is sent back as the Mac has it) | `Sources/Models/NoticeModels.swift`, `Sources/Views/RoutineEditView.swift`, `Sources/ViewModels/RoutinesViewModel.swift` | `Tests/NoticeTests.swift` |
| [~] | Watch app: dictate or type a message to an agent from the wrist — through the phone while it is in reach, else straight to the Mac, else queued for the phone; the reply arrives as the notification the phone gets | `Watch/WatchModel.swift`, `Watch/WatchRootView.swift`, `WatchShared/WatchLinkPayload.swift`, `Sources/Services/WatchLink.swift` | `Tests/WatchLinkTests.swift` |
| [~] | Settings tab: the paired Macs and usage; the fleet's controls (quiesce state and its one lever, planner passes, daily budget) folded away until a run is up or the fleet is held | `Sources/ViewModels/LeversViewModel.swift`, `Sources/Views/SettingsView.swift` | — |
| [~] | Approval gate review | `Sources/Views/GateReviewView.swift` | — |
| [~] | App entry and tab bar | `Sources/KiteloopMobileApp.swift` | — |
