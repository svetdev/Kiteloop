# Decisions

Append-only log of choices, findings, disproven assumptions and rules for this
repo, newest at the bottom. Only things that outlive the change itself — git
already records what changed.

**Public repo:** no client names, no financial detail, no half-formed opinions —
this file is visible to anyone.

Entry format:

```markdown
## [YYYY-MM-DD] Short title
**Kind:** decision | finding | disproven | rule
**What:** one or two sentences.
**Why:** the reason, not the mechanics.
**Evidence:** command output, number, PR or file.
**Status:** holds | superseded by [YYYY-MM-DD] <title>
```

## [2026-09-20] A landed item branch is removed
**Kind:** decision
**What:** After a merge lands — a run's own, an approval's, `POST /v1/backlog/land` — the item branch is deleted, and the project-open sweep removes every `kiteloop/*` branch the base already holds. A branch with a commit the base cannot reach is never deleted.
**Why:** The branch was kept as the audit trail of what ran, but once every commit on it is in the base the ref is the only thing left of it, and 345 such refs had accumulated on one project in three weeks. The item's Notes carry `Landed: merged as <sha>`, which is the trail.
**Evidence:** 345 local `kiteloop/*` branches on one project after three weeks; `WorktreeManager.removeMergedBranch` and `removeLandedItemBranches`.
**Status:** holds — supersedes the "keep the branch" rule the orphan sweep carried since 2026-08.

## [2026-09-20] Signal drafts carry the project's own verify
**Kind:** rule
**What:** A hotspot, flake, red-suite or escaped-defect draft runs the project's effective merge-verify; a project with none and no verify map has its findings left undrafted, with a log line saying so. `SignalDrafting.defaultVerify` is Kiteloop's own and a fallback for callers with nothing better.
**Why:** Seven of seven hotspot items on a non-Swift project carried Kiteloop's `xcodebuild` line and were unrunnable on arrival, each burning a diagnostic start.
**Evidence:** Seven of seven hotspot items unrunnable on arrival; `CoordinatorQueueRefill.withSignalDrafts`.
**Status:** holds

## [2026-09-20] The suite had not run since 2026-09-10
**Kind:** finding
**What:** Nine tests on `main` were red against code the 2026-09-12 to 2026-09-15 commits had changed (merge-gate default 30 minutes, the Landed note, reclaimed review checkouts, collapsed verify labels, backup refs before the object walk, a new file's line count), and `docs/suite-status.md` showed nothing after 2026-09-10. The suite script's preflight also refuses on an escapes baseline two force-unwrap fixes left looser than the code.
**Why:** The green row is the only evidence a change did not break a test, and a run that never happens leaves none.
**Evidence:** `docs/suite-status.md` last row 2026-09-10; `quality/tests/test-check-escapes.py` under `--strict`.
**Status:** holds — tightening the escapes baseline, with the command that check prints, is a person's commit.

## [2026-09-21] One WKWebView means one host, and the manager says which
**Kind:** rule
**What:** `WebPreviewWindowManager` owns whether the preview page is hosted inline or in the detached window: `isDetached` reports it and `closeDetachedWindow()` hands the page back. Any surface that is about to render `WebPreviewPanel` calls that first. There is still exactly one `WKWebView` and one `WebPreviewViewModel`.
**Why:** A view has one superview, so whichever host renders last silently steals the web view and the other goes blank. The fix is an owner of that fact, not a second web view.
**Evidence:** `Kiteloop/Kiteloop/Views/WebPreview/WebPreviewPanel.swift`; the presenter seam lets `WebPreviewWindowManagerTests` drive show and close with no `NSWindow`.
**Status:** holds

## [2026-09-21] A tool handler's refusals are a typed throw
**Kind:** decision
**What:** `web_scroll`'s argument reading is a typed-throwing parse (`throws(WebScrollRefusal)`) returning the one destination the call names, and `handleWebScroll` is left with the pane checks and the call. The refusal carries the exact sentence the agent reads back, as `MCPAuthorizationFailure` already does.
**Why:** The handler was cc 12 because every refusal was a return from the middle of it; a refusal that throws lets each argument be read by a piece small enough to hold one rule. Typed throws over an untyped one because the handler then needs no second `catch` for an error that cannot happen.
**Evidence:** `handleWebScroll` cc 12 → 6 and out of the complexity baseline; `Kiteloop/Kiteloop/ViewModels/ChatViewModel.swift`.
**Status:** holds

## [2026-09-21] Dismiss on the Interrupted Runs sheet reports like Resume does
**Kind:** rule
**What:** A Dismiss, or Dismiss All, either removes a run's checkpoints or leaves the row in `incompleteExecutions` with a `ResumeReport` saying why it could not. `WorkflowResumeService.dismiss` throws rather than swallowing the store's refusal, and a project with no resume service configured is reported, not silently ignored.
**Why:** A row vanishing is not a result. Checkpoints the delete never removed bring the run back at the next launch with no account of where it went — the same reason Resume reports every failure rather than clearing the row.
**Evidence:** `Kiteloop/Kiteloop/Services/WorkflowDismiss.swift`; `OrchestratorResumeTests.testDismissAllWithoutServiceReportsAndKeepsRows`.
**Status:** holds

## [2026-09-22] A hook forward is a success only once an agent has it
**Kind:** rule
**What:** `HookEngine` delivers a Forward to Agent rule through a handler the orchestrator installs, which resolves the rule's free-text target against the team by name and then by id and triggers that agent one chain-depth deeper. A target nobody answers to is a `.failed` record naming it, not a success.
**Why:** The action posted `.agentTriggered` with a nil object and the rule's *name* where the observer wanted the orchestrator and an *id*, so it reached nobody while the panel recorded every fire as delivered. A record that claims a delivery that did not happen is worse than the missing delivery. Carrying the firing context's depth through the handler is what keeps `maxChainDepth` biting once the action works.
**Evidence:** `Kiteloop/Kiteloop/Services/HookEngine.swift`; `HookEngineTests.testAForwardToAnAgentOnTheTeamTriggersThatAgent`, `…IsRecordedAsFailed`, `…StopsAtTheDepthLimit`.
**Status:** holds

## [2026-09-22] A hook's failure policy is one decision, offered only where it decides
**Kind:** rule
**What:** A failing, timed-out or non-zero-exit shell hook denies a turn only when its `failurePolicy` is `.deny` and the event supports blocking — one branch in `HookEngine.evaluate`, not two. The hooks panel draws the Allow/Deny on fail picker and the fail→deny badge only on events that can block, and leaves a stored policy on the other five untouched.
**Why:** A non-zero exit is exactly what `executeShell` records as `.failed`, so a second branch denying on the exit code alone fired for every failure the policy had just allowed: Allow on fail denied anyway. A control that cannot change an outcome is worse than no control — it reads as a promise the engine does not keep.
**Evidence:** `Kiteloop/Kiteloop/Services/HookEngine.swift`; `HookEngineTests.testANonZeroExitUnderAllowOnFailLetsThePromptThrough`, `KiteloopHookFailurePolicyTests.testThePanelOffersTheFailurePolicyExactlyWhereAHookCanBlock`.
**Status:** holds

## [2026-09-21] An avatar nobody picked is absent, not a placeholder name
**Kind:** rule
**What:** Every editor that writes an avatar carries it as `String?`, where `nil` is the picker's "Auto (by role)" state, and uses `AvatarPickerField`. No editor seeds its field with a name the pickers do not offer.
**Why:** `AgentAvatarView` draws an avatar it cannot resolve as text inside the circle, so a placeholder default is a user-visible defect the moment nothing maps the name to an image — which is what a hard-coded `bot_face_ui` was in both Settings editors.
**Evidence:** `Kiteloop/Kiteloop/Views/Settings/AgentCatalogView.swift`, `SpecialistRegistryView.swift`; `EditorAvatarDefaultTests`.
**Status:** holds

## [2026-09-25] Tool permissions are Claude Code's auto-mode call
**Kind:** decision
**What:** Every Claude session is spawned with `--permission-prompts none`; an agent with no mode set, and every unattended session (autopilot worker and reviewer, `HeadlessAgentRunner`'s helpers), runs with `--permission-mode auto`, so Claude Code's classifier decides each tool call. Kiteloop's own deny list for unattended runs (`UnattendedDenyRules`) is removed; an agent's own `denied` tools still go to `--disallowedTools`.
**Why:** A `--print` session has nobody to answer a prompt, and a short pattern list over command text was a weaker judge than the classifier while being one more layer to keep in step with it. The trade-off is accepted knowingly: the classifier can allow a command the list refused.
**Evidence:** `claude -p --permission-mode auto --permission-prompts none --output-format stream-json --verbose` on CLI 2.1.281 reports `permissionMode: "auto"` at init; a live probe showed the classifier allowed `sudo -n rm -rf <nonexistent path>` when explicitly asked to run it. `ClaudeCodeCLIRuntime.permissionArguments`.
**Status:** holds

## [2026-09-25] An unchanged backlog item is written back as it was read
**Kind:** rule
**What:** A BACKLOG.md write-back reuses an item's `sourceLine` whenever that line, re-read in the same file, still gives the item as it stands; only a changed item is re-rendered, and a re-rendered item whose line had no `verify:` of its own writes none while its command still equals `verify_default`.
**Why:** Re-rendering every line on each write made one status flip rewrite the whole file and copied `verify_default` onto every item, so a later change to the default reached none of them.
**Evidence:** `BacklogSerializer.line(for:verifyDefault:)`; `BacklogWriteBackTests`.
**Status:** holds

## [2026-09-25] A subagent's stream lines nest under its call; subagent text is not forwarded
**Kind:** decision
**What:** A tool call or result the CLI tags with `parent_tool_use_id` is kept on the transcript as a child of that `Agent`/`Task` call (`Message.ToolCall.parentToolUseID`), and the task, background and thinking-estimate notices fold into `AgentActivity`. The `rate_limit_event` line rides `StreamEvent.system` under its own type. Notices about background work that arrive after a turn's `result`, when no turn is listening, are held and open the next turn instead of being dropped. `--forward-subagent-text` is not passed.
**Why:** Without the parent id a subagent's calls were drawn as the main agent's. A background task outlives the turn that started it, so its end arrives between turns. `.assistantText` carries no parent, and every consumer that sums it into a turn's answer (headless runner, debate, consult) would take in the subagent's prose; forwarding it needs a parent on text first.
**Evidence:** CLI 2.1.281 stream `Kiteloop/KiteloopCore/Tests/Fixtures/stream-json/cli-2.1.281-subagent-background-thinking.jsonl`: the shell's `task_notification` and `background_tasks_changed: []` follow the first `result`. `AgentActivityTests`, `ClaudeCodeCLIRuntimeTests.testANoticeAboutBackgroundWorkBetweenTurnsOpensTheNextTurn`.
**Status:** holds, except that `--forward-subagent-text` is now passed — superseded on that point by [2026-09-25] A subagent's text and thinking are forwarded, nested and never an answer

## [2026-09-25] A turn the CLI starts by itself is a turn of its own
**Kind:** decision
**What:** After a turn's `result`, the stdout reader keeps routing lines (`UnpromptedTurnTracker`): notices about background work are held, a `system`/`init` or assistant line opens an unprompted turn whose lines through its `result` go to a stream of their own, handed via `AgentRuntime.unpromptedTurns(of:)` and `Orchestrator.installSession` to the agent's chat, which runs it like a sent turn (messages, cost, transcript, working state, watchdog) with no human message. A send made while such a turn is open is held by the runtime until its `result`; in the chat, a message typed meanwhile is queued as during any turn. A turn from a session the agent no longer has (cleared, restarted, switched, stopped) is dropped, and one cleared mid-way stops writing at its next event. For a workflow node the unprompted turn counts only when the node is waiting on a background-agent launch: it then goes through `finishTurn` and hands off, as the nudge's turn would; otherwise it is shown and marks the turn done, completing nothing. An agent with no chat has its unprompted turns run unheard, sends still waiting for their `result`.
**Why:** The CLI answers background work finishing with a turn nobody sent, and dropping it lost the agent's reaction; worse, a send made while it ran got its `result` and ended before the reply. Counting it for a node only when the node waits on a launch keeps a background shell's late report from completing the next node the worker is on.
**Evidence:** `Kiteloop/KiteloopCore/Tests/Fixtures/stream-json/cli-2.1.281-subagent-background-thinking.jsonl` lines 26–34: notices, then a second `init`, text and `result`. `ClaudeCodeCLIRuntimeTests.testATurnTheCLIStartsByItselfAfterTheResultArrivesAsATurnOfItsOwn`, `…testASendMadeDuringTheCLIsOwnTurnWaitsForItsResult`, `ChatViewModelUnpromptedTurnTests`.
**Status:** holds — a Kiteloop MCP tool call inside an unheard unprompted turn gets no answer until the bridge's own timeout.

## [2026-09-25] A subagent's text and thinking are forwarded, nested and never an answer
**Kind:** decision
**What:** Every session is spawned with `--forward-subagent-text`. `.assistantText` and `.thinking` carry an optional `parentToolUseID`, as tool calls do, and so do the chat messages made from them (`Message.parentToolUseID`, absent from chats saved before). The chat draws a subagent's text and thinking under its `Agent` row with its calls, never at the top level. Every consumer that sums `.assistantText` into an agent's answer — `HeadlessAgentRunner`, the debate, a consulted specialist's reply, `message_agent`, `broadcast_agents` — takes only text with no parent.
**Why:** The subagent's own report and reasoning were invisible. Forwarding them waited only on text having a parent, without which a subagent's prose would leak into answers machines read: a verdict, a proposal, a teammate's reply.
**Evidence:** `claude -p --forward-subagent-text --output-format stream-json --verbose` on CLI 2.1.281: the subagent's thinking and closing text arrive as `assistant` lines with `parent_tool_use_id` set (`Kiteloop/KiteloopCore/Tests/Fixtures/stream-json/cli-2.1.281-forward-subagent-text.jsonl`). `ChatViewModelSubagentTextTests`, `HeadlessAgentRunnerTests.testASubagentsTextIsLeftOutOfTheReply`, `DebateOrchestratorTests.testASubagentsTextIsLeftOutOfTheProposal`.
**Status:** holds

## [2026-10-02] What runs before a merge is said in one place: the verify map, tracked in the repo
**Kind:** decision
**What:** The verify map — which changed paths require which checks, each rule carrying the command that runs it — becomes the one place a project says what stands between a diff and its base. It moves out of the gitignored `.kiteloop/` into the tracked repo; the per-project `autoMergeVerifyCommand` becomes a rule matching every path; the backlog's `verify_default` goes; an item's `verify:` is optional and holds only checks particular to that item. The merge gate runs the rules the diff's paths match plus the item's own checks.
**Why:** Four sources decided it and drifted apart: 361 distinct `verify:` lines in one backlog, mostly copies of one standard chain that hand-grooming kept getting wrong; a `verify_default` still naming the plain `build` that never compiles the tests; and a map that already runs the checks an item left out, but which nobody reviews because it is not in git and a fresh clone does not have it.
**Evidence:** `grep -oE '\| verify: [^|]*' BACKLOG.md | sort -u | wc -l` → 361 on 2026-10-02; `VerifyCoverage` runs a gap on the branch since 2026-09-25 (`e501b1b`); `git ls-files .kiteloop/verify-map.json` → nothing.
**Status:** holds

## [2026-10-02] The Specialist Registry and Kiteloop's own hooks are removed
**Kind:** decision
**What:** The Specialist Registry (its settings page, `CrossProjectConsult`, and the @mention lookup it backs) and Kiteloop's own hooks (`HookEngine`, its settings page and the project config's `hooks` fields) are removed. Agents for hiring stay in the Agent Catalog; hooks are Claude Code's own, edited on the one Hooks page and enforced by the CLI.
**Why:** Neither was used. Each duplicated something that is: the registry, the Agent Catalog; Kiteloop's shell hooks, Claude Code's hooks. Two of thirteen settings pages, a service and a hook engine went to features nobody had configured. Forward-to-agent, the one Kiteloop-only hook action, is lost; nothing used it.
**Evidence:** on 2026-10-02 `~/.kiteloop/specialists.json` did not exist; across the four projects Kiteloop hooks configured: 0, Claude Code hooks: 5 (`.claude/settings.json`).
**Status:** holds

## [2026-10-12] One sidebar drawer is open at a time
**Kind:** decision
**What:** The Coordinator, Fleet and Waiting on you drawers are mutually exclusive: opening one closes the others. Their three saved open flags stay; when more than one is saved as open, the leftmost (Coordinator, then Fleet, then Waiting on you) is the one shown.
**Why:** Two drawers side by side left the center column a strip and nobody reads two at once. The flags never recorded which drawer was opened last, so a fixed left-to-right order is the only deterministic answer for flags saved before this.
**Evidence:** `SidebarDrawer` in `KiteloopCore/Sources/KiteloopCore/Models/SidebarDrawer.swift` and `SidebarDrawerTests`.
**Status:** holds

## [2026-10-25] The control API listens on a BSD socket, not NWListener
**Kind:** disproven
**What:** `NWListener` with `requiredLocalEndpoint` 127.0.0.1 binds only the loopback address. It fails with `EADDRINUSE` whenever any other socket holds the same port on any address, so the control API could not come up while the pairing forwarder ran. `HTTPServer` now listens through `bind(2)` on 127.0.0.1 (`LoopbackListener`), which coexists with the forwarder's sockets. A second listener on 127.0.0.1 itself is still refused.
**Why:** The forwarder starts at login and keeps running whenever Kiteloop is quit, so every relaunch lost the port. Starting the app before the forwarder by hand was the workaround, and it kept being needed.
**Evidence:** With a socket held on 192.168.1.5:4599 or 0.0.0.0:4599, three `NWListener` variants (reuse on, reuse off, loopback interface required) failed with errno 48, while `bind` on 127.0.0.1:4599 succeeded. `HTTPServerTests.testListenerComesUpBesideASocketHoldingThePortOnOtherAddresses`.
**Status:** holds

## [2026-11-02] No hosted CI
**Kind:** decision
**What:** The repository carries no GitHub Actions workflows, and Actions is turned off on the GitHub repository. Every check (the unit suite, the phone companion's tests, releases) runs on a Mac, as `CONTRIBUTING.md` lists under "Before you open a pull request".
**Why:** The maintainer does not want CI running on GitHub for this repo. A workflow file left in place while Actions is off would read as a check that runs, and pushing one needs a token with the `workflow` scope.
**Evidence:** `gh api repos/svetdev/Kiteloop/actions/permissions` answers `"enabled": false`; `.github/` holds only the issue and pull-request templates.
**Status:** holds

## [2026-11-02] The Planner and the Fleet share one drawer
**Kind:** decision
**What:** The Coordinator drawer is gone. The Fleet drawer carries the fleet's state and Pause, then the Planner's state, controls and recent passes, then one Projects table with the Planner's last-24h report as a column. The sidebar's Fleet row opens it at the top and its Planner row at the Planner section; the daily budget is shown once, in the sidebar.
**Why:** The owner asked on 2026-10-13 to uncrowd the Autopilot with the Planner and Fleet open. Running work unattended is one question split over two drawers, each with its own projects table.
**Evidence:** `FleetDrawer` (`Kiteloop/Kiteloop/Views/Portfolio/FleetDrawer.swift`), `CoordinatorPanel.plannerOnly`, the `last 24h` column in `FleetBoard`; `FleetDrawerPlannerTests`.
**Status:** holds

## [2026-11-10] A run that lands its own work always takes the gate path
**Kind:** rule
**What:** With `approvalGate: land`, a review-passed run goes to `awaiting-approval`, merges and then approves itself, even when the Backlog Flow's "Require human approval before Done" is off. That toggle marks an item Done on the spot only when the run will not merge (a `propose` project, or a run salvaged by its own `verify:`), and such an item's Notes name the unmerged branch.
**Why:** The merge hangs off the gate. Marking Done before it left every review-passed run `done` with its commit on a branch and no merge attempt, and each following item forked from a base one item behind.
**Evidence:** GitHub issues #2 and #3; `BacklogAutopilot.marksDoneWithoutGate`, `BacklogAutopilotAutoApprovalTests`.
**Status:** holds

## [2026-11-10] Grounding reads the tree a run forks from
**Kind:** decision
**What:** When `baseBranch` names a local branch the project folder is not on, the grounding check indexes that branch's tree (archived out of git into a scratch directory); the checkout still answers for paths as a second corpus.
**Why:** A check that reads one tree and gates a run that forks from another refuses true items. The checkout is kept for paths because files git does not track are real there, and this check errs towards a missed refusal.
**Evidence:** GitHub issue #1; `GroundingCheck.BaseTree`, `GroundingCheckBaseBranchTests`.
**Status:** holds

## [2026-11-10] A red project-wide verify is asked of the base once per tip
**Kind:** decision
**What:** When a verify-map or merge-verify step fails on the merged tree, the gate runs the same command on the base tip alone and says so in the refusal when the base fails it too. The item's own `verify:` is never asked of the base, nor is a step the deadline killed; the answer is remembered per project, tip and command for the life of the process.
**Why:** A base that is already red was being attributed to each branch in turn. An item's `verify:` is expected to fail without the item's change, so its failing on the base says nothing.
**Evidence:** GitHub issue #4; `WorktreeManager.attributingToBase`, `WorktreeManagerTests`.
**Status:** holds

## [2026-11-10] `copilot` names the runtime, not a model
**Kind:** rule
**What:** An agent whose model is `copilot` sends the bridge no model and takes Copilot's first; `copilot-<name>` asks for `<name>`. The bridge matches a name as a family, then as an id, and answers an unknown one with an error listing what is available. Its `done` frame names the model that answered.
**Why:** `copilot` matched no Copilot family, so every such agent was answered by whichever model VS Code listed first, and nothing recorded which.
**Evidence:** GitHub issue #5; `CopilotBridgeRuntime.bridgeModel(for:)`, `copilot-bridge-extension/src/copilotBridge.ts`.
**Status:** holds

## [2026-11-10] In-app updates are Sparkle, fed from kasatkin.ai
**Kind:** decision
**What:** The app updates itself through Sparkle 2, reading `https://kasatkin.ai/kiteloop/appcast.xml` (`SUFeedURL`); the zips stay on GitHub Releases and `make-release.sh` writes the feed entry. The build number is the version (`CURRENT_PROJECT_VERSION = $(MARKETING_VERSION)`). The earlier notify-only check against GitHub's `releases/latest` is removed.
**Why:** A notice with a download link left every other Mac to be updated by hand, and only told a copy at launch that never comes for an app left running. The feed sits on a domain we own because its address is in every shipped copy and can never change, while the host behind it can; the main site rather than a subdomain for one less thing to run. Sparkle orders releases by build number, which was a constant `1`.
**Evidence:** `Services/SoftwareUpdater.swift`, `Kiteloop/Kiteloop/Info.plist`, `scripts/make-release.sh` (`run_appcast`), `docs/release-runbook.md`.
**Status:** holds

## [2026-11-10] The update relaunch has no run-awareness of its own
**Kind:** decision
**What:** Nothing postpones Sparkle's relaunch while runs are in flight. Sparkle quits the app the way Cmd-Q does, so `AppDelegate.applicationShouldTerminate` asks its existing fleet question, and an update whose quit was cancelled installs at the next quit.
**Why:** A second mechanism deciding when the app may quit would have to agree with the first forever.
**Evidence:** `AppDelegate.applicationShouldTerminate`, `FleetQuitPrompt`.
**Status:** holds — an installed 0.4.9 updated itself to 0.5.0 from the published feed on 2026-11-12; the relaunch with a run in flight is still unobserved.

## [2026-11-10] An attended session's prompts are Kiteloop's to answer
**Kind:** decision
**What:** A chat agent's session is spawned with `--permission-prompts host --permission-prompt-tool stdio`, so what a terminal would ask — leave for a call, a subagent's included; the model's own questions; a plan — arrives as a `control_request` on its stdout and is answered on its stdin from a card in the chat. An unattended session keeps `--permission-prompts none`. Supersedes the "permissions are flags, not a conversation" rule for attended sessions.
**Why:** With prompts off, a call that would have asked was refused where nobody saw it until the turn ended, a subagent's refusals never surfaced at all, and nothing could be allowed for good from the chat.
**Evidence:** Probed against CLI 2.1.322: `host` alone still denies; with the stdio prompt tool the request arrives and `allow` / `deny` / `updatedPermissions` are honoured, `agent_id` names a subagent's task, `AskUserQuestion` takes `updatedInput.answers`, `ExitPlanMode` takes a `setMode` with its approval, and an interrupt sends `control_cancel_request`. `Runtime/PermissionPrompt.swift`, `Services/PermissionCards.swift`.
**Status:** holds

## [2026-11-10] An open prompt waits; nothing times it out
**Kind:** rule
**What:** A permission, choices or plan card stays open until it is answered on the Mac or a phone, or the session takes the question back. No timeout answers it, and the chat's ten-minute silence watchdog does not count a session stopped on a card as hung.
**Why:** A deadline that denies is a decision made for the person by a clock, and one that allows is worse; the agent reading as waiting on you is the honest state.
**Evidence:** `ChatViewModel.openPromptCount`, `runTurnWithWatchdog`; `PermissionCardsTests`.
**Status:** holds

## [2026-11-10] Prompts travel beside the turn, not inside it
**Kind:** decision
**What:** The runtime hands a session's prompts to one per-session listener (`AgentRuntime.permissionPrompts(of:)`) instead of yielding them into the turn's event stream; the orchestrator keeps the ids a session still waits on and takes them back when the session stops or is replaced, and a prompt for an agent with no chat is refused at once.
**Why:** A subagent outlives the turn that started it and asks after that turn's `result`, when no turn is listening and everything else is dropped; a prompt lost there stops the session for good.
**Evidence:** `ClaudeCodeCLIRuntimePermissionPromptTests`, `Orchestrator+PermissionPrompts.swift`.
**Status:** holds

## [2026-11-10] The modes that promise to ask do not pre-approve the agent's tools
**Kind:** decision
**What:** An attended session in `default`, `acceptEdits` or `plan` is spawned with only the agent's MCP tools and spelled-out rules in `--allowedTools`; its built-in tools are the CLI's to ask about. `auto`, `dontAsk`, `bypassPermissions` and every unattended session keep the whole list approved. A mode change across the two groups replaces the process.
**Why:** `--allowedTools` approves, so with the whole list passed an agent in Ask never asked before Bash or Edit — the mode's name was untrue. Auto is left alone because its users chose not to be asked, and the list keeps listed tools out of the classifier.
**Evidence:** CLI 2.1.322 with no built-in tool approved: `default` reads without asking and asks before Write; `acceptEdits` writes and runs `touch` without asking and asks before `python3 -c`. `ClaudeCodeCLIRuntime.buildAllowedToolsArgs`, `Orchestrator.liveSessionTakes`.
**Status:** holds

## [2026-11-13] A routine is a chat turn on a schedule, not a new kind of run
**Kind:** decision
**What:** A routine sends its prompt through the same path as `POST /v1/agents/message`, to an agent that already exists, and adds only a trigger and an optional check command. It has no tools, permissions or output types of its own.
**Why:** Everything a scheduled watcher needs to be bounded by — the agent's tool list, its permission mode, the cards it stops on, the daily budget — already bounds a chat turn. A second engine with its own contract would have to agree with those forever.
**Evidence:** `RoutineRunner`, `RoutineEndpoints.swift`.
**Status:** holds

## [2026-11-13] Routines live outside every project
**Kind:** decision
**What:** Routines and their ledger are `~/.kiteloop/routines.json` and `routine-runs.jsonl`, mode 0600, rather than a file in the project's `.kiteloop/`.
**Why:** A routine's prompt names the people and systems it watches, and a project folder is often a repository other people read.
**Evidence:** `RoutineStore`.
**Status:** holds

## [2026-11-13] A missed daily routine is owed, a missed poll is not
**Kind:** rule
**What:** An `at` routine whose time passed while the Mac slept or its project was closed runs at the next look, recorded with the time it was due. An `every` routine's occurrence is owed only until the next one would have come. Nothing from before a routine was armed, or before its trigger last changed, is owed.
**Why:** A brief that is late is still wanted; a poll that is late has been replaced by the next poll, and one outside its hours was never asked for.
**Evidence:** `RoutineSchedule.owed`, `RoutineScheduleTests`.
**Status:** holds

## [2026-11-13] The outbound gate is an ask rule and an editable permission card
**Kind:** decision
**What:** An agent's `askFirst` rules are passed to its sessions as `--settings {"permissions":{"ask":[…]}}`, and a permission card's allow may carry the call's text fields reworded (`updatedInput`). There is no separate gate store or connector that performs the write: the agent's own call is what is approved, reworded or refused.
**Why:** The CLI already stops the call, waits without limit and runs it with whatever input the host answers with, so "draft, approve, send" needs no second path that could send something the card did not show.
**Evidence:** CLI 2.1.322, `auto` mode with `--allowedTools Bash` and an ask rule `Bash(touch:*)`: the call arrives as `can_use_tool` with no `permission_suggestions`; answered with a changed `command`, only the changed command ran. Without `--permission-prompt-tool stdio` the same rule refuses the call. `ClaudeCodeCLIRuntime.askFirstArguments`, `PermissionCards.allow`.
**Status:** holds

## [2026-11-13] A question a chat ends on is carried across a restart
**Kind:** decision
**What:** When a saved chat's last message is an unanswered `ask_human` or an open choices card, loading it keeps the question open instead of lapsing it, and the answer is sent to the agent as a message naming what was asked. A call waiting on leave to run and a plan card still lapse, and so does a question with anything after it.
**Why:** The call that was waiting died with the session, but the conversation is resumed and the question is still the next thing to settle; dropping it left a scheduled agent's decision request invisible after any relaunch. A permission card is different: the call itself is gone and the agent has to make it again.
**Evidence:** `CarriedQuestions`, `ChatViewModel.loadSessionMessages`, `ChatViewModelCarriedQuestionTests`.
**Status:** holds

## [2026-11-14] `ask_human` arrives over the tool bridge, not as a tool call that ends the turn
**Kind:** finding
**What:** With the agent's Kiteloop tools served by the bridge, the CLI's own `tool_use` is named `mcp__kiteloop-tools__ask_human` and the call reaches the chat as an `.mcpToolCall` named `ask_human`. Only a `.toolUse` named exactly `ask_human` paused the turn, so the bridge call was answered "Error: unhandled tool" and no question was ever put to the person. The bridge call now opens the question and is held until the person answers; the older tool-call path is kept.
**Why:** Every test of the question drove a `.toolUse`, which the real CLI never sends for this tool, so the suite stayed green while the feature did nothing.
**Evidence:** A live agent on CLI 2.1.322 asked to use `ask_human`: two calls, both "Error: unhandled tool"; after the change the question was open over `GET /v1/agents/transcript`, the agent read `waitingForHuman`, and its reply followed the answer. `ChatViewModel.handleMCPToolCall`.
**Status:** holds

## [2026-11-14] A companion's checkout on its base is fast-forwarded, not moved under
**Kind:** decision
**What:** Landing a multi-repository item moves a companion's base by compare-and-swap only when nothing has that branch checked out. When the companion's own checkout is on it — the usual case — the checkout is fast-forwarded, refused beforehand if it holds uncommitted changes to a file the merge touches, and undone with `reset --keep` if a later repository refuses. ADR-0005 as proposed had every ref move by `update-ref`.
**Why:** `update-ref` under a checked-out branch leaves the checkout's index and files at the old commit while `HEAD` names the new one, so the next `git status` there shows the merge as uncommitted reversals. The project's own landing already makes this distinction.
**Evidence:** `CompanionMerge.landing(for:root:)`, `CompanionMergeTests.testLandFastForwardsACheckoutOnItsBase`, `testRollbackUndoesAFastForwardAndARefMove`.
**Status:** holds

## [2026-11-14] A rollback never overwrites a repository someone has moved since
**Kind:** rule
**What:** When one repository of a multi-repository landing refuses, each repository already landed is put back only if it is still exactly where the landing left it. One that has moved is left alone and named in the refusal as holding the merge on its own.
**Why:** The alternative is discarding a commit a person made in the seconds between two landings to keep a guarantee they never asked for. A named half-landing is recoverable by hand; a silently discarded commit is not.
**Evidence:** `CompanionMerge.isPutBack`, `CompanionMergeTests.testRollbackNamesARepositorySomeoneMovedSince`.
**Status:** holds

## [2026-11-14] A recovery commit in a companion bypasses its hooks, signing and identity
**Kind:** rule
**What:** When teardown commits a companion worktree's loose changes and the repository refuses the commit, the commit is made again with `--no-verify`, signing off and a fixed `Kiteloop` identity. Only on the run's own `kiteloop/<item-id>` branch, and only after the ordinary commit failed.
**Why:** The worktree is force-removed straight after, so a refused commit took the only copy of the worker's changes with it and the log read "nothing changed". Hooks and signing guard what reaches a base; this commit is how the work survives long enough to be reviewed at all.
**Evidence:** `CompanionCheckouts.commitLooseWork`, `CompanionCheckoutsTests.testLooseWorkIsCommittedEvenWhenTheRepositorysHookRefusesTheCommit`.
**Status:** holds

## [2026-11-14] A red base is not looked for when the item spans companions
**Kind:** decision
**What:** A failed project-wide verify step is normally re-run on the base alone, to say when the base fails it too. That is skipped for an item with companions.
**Why:** The base-only tree has no companions under `.kiteloop/repos/`, so a command that reaches into one fails there whatever the base's state, and the refusal would blame a base that had no part in it — an answer then remembered for as long as the app runs.
**Evidence:** `WorktreeManager.runScratchMergeAndLand`, `WorktreeSessionCompanionTests.testARedProjectWideVerifyIsNotBlamedOnABaseThatHasNoCompanions`.
**Status:** holds

## [2026-11-15] A release bumps the patch
**Kind:** rule
**What:** Each release increments the patch version, whether it carries fixes or new capability. The minor version moves only when the maintainer asks for it.
**Why:** The minor was climbing with nearly every release, so it had stopped saying anything about the size of a change.
**Evidence:** 0.5.0, 0.6.0 and 0.7.0 shipped within five days; the release after 0.7.0 is 0.7.1.
**Status:** holds — supersedes "patch for fixes, minor for new capability" in `CLAUDE.md` and `docs/release-runbook.md`.

## [2026-11-16] Control token scopes nest
**Kind:** decision
**What:** A scoped control token's scope is one of `read`, `operate` and `configure`, and they nest: `configure` includes `operate`, which includes `read`. No scoped token resolves a human gate or manages `/v1/tokens`; only the full control token mints, lists or revokes them.
**Why:** Driving work needs to see what it drives, and setting a team up needs to try it, so separate scopes would have every useful token hold two or three. Keeping token management to the control token stops a scoped token minting a wider one.
**Evidence:** `ControlScope.includes`, `ControlRoute.scope`, `KiteloopControlServer.scopeRefusal`; `ControlRouterTests.testScopesNest`.
**Status:** holds

## [2026-11-17] A pack is a folder with a `pack.json`, and inspecting it repeats no secret
**Kind:** rule
**What:** A pack's `pack.json` holds `name`, `version`, an optional `description` and four optional lists of paths relative to the pack folder: `agents` (directories holding an `agent.json`), `routines` (one routine per file), `connectors` (a map of server name to MCP server entry per file) and `templates`. A listed path that is absolute, climbs through `..` or leaves the folder through a symlink refuses the whole pack. Inspection reports the names of a connector's `env` and `headers` keys and never their values, and a decoding error is reported in fixed words rather than the decoder's own, which can quote the file.
**Why:** The inspection is what a person reads before letting someone else's setup in, and it is shown on screen and will be returned over the API, so a value in it is a value leaked. Listing every part by path means a pack holds exactly what its manifest says and cannot reach a file beside it.
**Evidence:** `PackManifest`, `PackInspector.resolve`, `PackInspectorTests.testNoSecretValueAppearsAnywhereInTheInspection`, `testAListedPathThatLeavesThePackThroughASymlinkIsRefused`.
**Status:** holds — a secret written into a connector's command line or URL is still shown, as part of what the connector runs.

## [2026-11-17] A project's space is a label in its own config, and an unknown one reads as unassigned
**Kind:** decision
**What:** A project's space is the optional `space` in its `.kiteloop/config.json` — `work` or `personal`, absent for unassigned — and `unassigned` is a value of the `?space=` filter only, never stored. A stored value this build has no name for loads as unassigned instead of refusing the file.
**Why:** A config the decoder refuses is moved aside and the project reads defaults, which would unpark a paused project over a mistyped label; the label is not worth that. Keeping it in the project's config means a project with no space is byte-for-byte the project it was.
**Evidence:** `ProjectSpace`, `ProjectSpaceFilter`, `ProjectConfig.init(from:)`; `KiteloopProjectConfigStoreTests.testAnUnknownSpaceReadsAsUnassignedWithoutRefusingTheFile`.
**Status:** holds — the label isolates nothing yet; budgets, connectors and memory per space are later slices.

## [2026-11-17] A spend forecast is read off the ledger, and says when it cannot be made
**Kind:** rule
**What:** `GET /v1/spend/forecast` works only from rows the spend ledger holds: a routine's next run is the median of its latest runs with their cheapest and costliest as the range, and a project's month is its month to date divided by the days begun times the days in the month. A routine with fewer than three charged runs reports no figures, only how many runs it has.
**Why:** A forecast built on a price list or a tuned model is a guess that reads as a measurement. Under three runs a median has no middle run distinct from the ends, so the honest answer is the count. The window of twenty latest runs is the one bound that is a choice, not a derivation: it keeps a routine whose prompt or model changed from being forecast off how it used to run.
**Evidence:** `SpendForecast.fewestRuns`, `SpendForecast.runsConsidered`, `SpendForecastTests`.
**Status:** holds — the projection is compared to no budget; no monthly budget exists.

## [2026-11-17] An event fires a routine by kind and project only, and never the turn that raised it
**Kind:** rule
**What:** A routine whose trigger is `on` fires when the feed publishes an event of that kind in its project; nothing in the event's subject or title chooses the routine or the agent, and both only appear under the prompt. An event the routine's own agent raised, or one an agent raised inside a turn a routine started, is refused and written to the ledger.
**Why:** A routine's turn files notices of its own — a question, a permission card — and each would otherwise fire the routine again, or a second routine that fires the first, for as long as the day's budget lasts.
**Evidence:** `Routine.matches`, `RoutineRunner.echo`; `RoutineRunnerTests.testAnEventARoutinesOwnAgentRaisedDoesNotFireIt`, `testAnEventRaisedInsideARoutinesTurnFiresNoRoutine`.
**Status:** superseded by [2026-11-17] A routine is in a chain once, and an unseen chain is everything since the last outside cause — the own-agent refusal stands; an event raised inside another routine's turn now fires a routine not yet in that turn's chain, and a queued prompt's turn is followed.

## [2026-11-17] A worker cut short by its turn cap is continued once, in the same worktree
**Kind:** decision
**What:** A worker that used its whole turn budget and left changes or commits in its worktree gets one more pass there — same branch, same session, same item run — before the item is blocked. One, with no setting: the bound is the pass itself, not a number. A continuation that is cut short again or leaves `HEAD`, the diff and the untracked files unchanged blocks the item with the same note as before, and a first pass that left nothing is not continued.
**Why:** A blocked item's next run starts on a fresh branch and replaces the work, so a turn cap made the same work be paid for twice. A second continuation would only be a larger turn budget under another name, and that budget is already derived from the project's runs. The cost caps and the budget stay the hard stop: both passes are one item's spend.
**Evidence:** `CutShortContinuation`, `BacklogAutopilot.finishingCutShortWork`, `CutShortContinuationTests`, `BacklogAutopilotPreReviewGateRunTests.testACutShortWorkerThatLeftWorkIsContinuedInTheSameWorktree`.

## [2026-11-17] A grooming the grounding check refuses is corrected by the groomer, and never written
**Kind:** decision
**What:** A grooming pass judges its proposal with `GroundingCheck` and hands a refusal back to the model to reword, for as many rounds as a failing pull-request check gets fix rounds (`GroomingCorrection.maxRounds` is `PullRequestChecks.maxFixRounds`). A proposal still refused is not written — by Apply or by the unattended pass. The rule and the pickup check are unchanged.
**Why:** The verdict was computed at grooming and acted on only at pickup, when the model that wrote the citation was gone and the only one left to fix it was a person finding a parked draft. The bound is borrowed because the case is the same one — a machine check refused the work and its author gets the refusal — and a second number would have to be argued for separately.
**Evidence:** `BacklogGroomer.propose`, `BacklogViewModel.writeGrooming`, `GroomingCorrectionTests.testTheRewordingThePromptAsksForClearsTheCheck`.
**Status:** holds

## [2026-11-17] Starting a run is answered by the autopilot's decision, not by a wait
**Kind:** decision
**What:** `POST /v1/runs` is held until the start is decided and has two answers: 202 with the execution's id, or 409/422 with the reason no run exists. The 202 `starting` reply with no id, and the background watch behind it, are gone. A start whose queue was accepted and which returns without creating an execution is decided as a refusal, `workflow-did-not-start`.
**Why:** A fixed wait is a guess at how long deciding takes, and each time it was short the caller was told "don't know" and left to find out some other way whether a run existed. The pickup gates and the base check routinely decide later than any window worth holding.
**Evidence:** `AttemptDecisions`, `BacklogAutopilot.awaitStartDecision(afterAttempt:)`, `settleStartDecision(since:)`; `AttemptDecisionsTests`, `KiteloopControlServerStartRunTests`.
**Status:** holds — a second `start()` refused as `run-in-flight` while the first is still spinning up decides nothing; the first one's outcome answers both callers.

## [2026-11-17] A sitting ends on an event, and one item is not a sitting
**Kind:** decision
**What:** A sitting of runs in a project is the scheduler's unbroken stretch of starts there, ended by its next look that holds with none of its runs in flight, or one autopilot run over more than one item, ended by its record closing. A run of a single item is not a sitting. The summary of one is read off `PersistedRunRecord` rows over the sitting's window and nothing is recorded for it.
**Why:** The scheduler and `POST /v1/runs` both start one item per autopilot run, so taking every autopilot run as a sitting would file a summary after each item — the item-by-item reading the summary exists to replace. The hold is the event at which the scheduler has stopped; a quiet period measured on a clock would be a guess at how long a night is.
**Evidence:** `OpenSittings`, `SittingSummary.build`, `CoordinatorRunScheduler.endSittings(at:)`, `MainWindow.wireRunEnds`; `SittingSummaryTests`.
**Status:** holds — a queue that empties and is refilled minutes later is two sittings and two notices.

## [2026-11-17] A base that moves during a gate refresh is merged in by the app, not handed to a person
**Kind:** decision
**What:** When a gate-refresh round ends with the branch behind the base again, the app merges the base into the branch itself and runs the item's `verify:` on the result, for as many merges as a run gets review rounds (`maxRetries`). A merge that conflicts is aborted and fails the round, as does a failing verify or a base still ahead after the last merge. No second worker turn is spent on it, and a worker turn that merged nothing is covered by the same merge when it is clean.
**Why:** "Still behind after the round" was filed like a refusal, though nothing had been refused: another commit had landed while the round ran. A clean merge carries no intent, so the verify stands in for review exactly as it does for the round itself. The bound is borrowed because a second number would have to be argued for separately.
**Evidence:** three items left at the gate in one night, each by a commit landing during its round; `GateCatchUp`, `WorktreeManager.mergeBaseCleanly(for:base:)`, `GateCatchUpTests`.
**Status:** holds

## [2026-11-17] A routine's watched folder is inside its project, and a change during a routine's turn is the turn's own
**Kind:** rule
**What:** A `watch` trigger names a folder relative to the routine's project; an absolute path, `~` or `..` is refused when the routine is written, and the folder is resolved through its symbolic links again before a watcher is made and before every firing, so one that leads outside the project never fires. A change that falls inside a routine-started turn in the same project is refused as that turn's own, once per stretch.
**Why:** A routine can do only what its agent could already be asked to, in its project; a folder anywhere on the Mac would let a file dropped by anything start a turn. A watcher cannot say who changed a file, so the only bound on a routine that writes where it watches is when the change happened — the same idea as an event raised inside a routine's turn.
**Evidence:** `WatchedFolder.resolve`, `RoutineTurnWindows`, `RoutineRunner.folderChanged`; `WatchedFolderTests`, `RoutineRunnerTests`.
**Status:** holds for where a watched folder may be; the refusal of every change made during any routine's turn is superseded by [2026-11-17] A routine is in a chain once, and an unseen chain is everything since the last outside cause — a queued prompt's turn is now followed, and a change inside another routine's turn fires a routine not yet in that turn's chain.

## [2026-11-17] What a configuration costs before its first turn is reported in bytes, not tokens
**Kind:** decision
**What:** `firstTurn` on the `PATCH /v1/agents` reply gives each part of the composed system prompt its size in bytes of UTF-8 text. No token figure is derived from it.
**Why:** The repo holds no characters-per-token ratio and no tokenizer, so a token count would be an invented constant presented beside `contextTokens`, which is measured. Bytes are measured and still show which part is heavy.
**Evidence:** `FirstTurnCost`, `MemoryManager.systemContextSections`; `FirstTurnCostTests`. `composeSystemContext` is those sections joined, so the two cannot drift.
**Status:** holds — MCP tool schemas, built-in tools and the CLI's own prompt are outside the figure.

## [2026-11-17] A team change that waits on a person is applied only from its approved card
**Kind:** rule
**What:** While `agentChangesNeedingApproval` lists `team`, an agent's `hire_agent` or `fire_agent` takes effect only from the card a person approved. A call that reaches the tools by any other route, and so has no request to hold open, is refused, and a second change asked for while one waits is refused rather than replacing it. The control API's `POST` and `DELETE /v1/agents` are not covered: a caller holding the operator token still changes the team with no card.
**Why:** A gate checked at one entry point holds only until a second entry point appears, so the refusal sits where the tools are dispatched and the approval is the single place that applies the change. The log records the team the approval left, since a hire can still fail after it is approved.
**Evidence:** `ChatViewModel.teamChangeWithoutCard`, `applyTeamChange`, `holdConfigChange`; `ChatViewModelConfigChangeTests`.
**Status:** holds

## [2026-11-17] Answering for the person is a human gate, whatever the answer
**Kind:** rule
**What:** A control API route that answers something an agent put to the person — a permission card, a plan, an `ask_human` or choices question, a memory proposal — or that moves an agent's permission mode is a human gate: the control token and a paired phone call it, the operator token and every scoped token get 403. Refusing is gated with approving, and `/mode <name>` sent through `POST /v1/agents/message` is refused as the mode route is.
**Why:** The operator token was kept from approving work but could clear the card that stopped a tool call, its holder's own included, or put itself in a mode that never asks — which makes every card advisory. No code path has one agent answer another's card, so nothing legitimate is lost; a refusal is gated too because the route is the person's voice either way, and one rule per route is one that cannot be half-applied.
**Evidence:** `ControlRoute.answersForThePerson`, `ControlAccess`; `ControlAccessTests`. The only callers of these routes in the repo are the phone and tests.
**Status:** holds — a routine whose prompt is `/mode <name>`, and `permissionMode` on `POST /v1/agents` and `PUT /v1/projects/settings`, are configuration writes and still open to the operator token.

## [2026-11-17] An agent's configuration change over the API is held, keyed on the credential
**Kind:** rule
**What:** A control API call that needs the `configure` scope and is not a read, made with the operator token or a scoped token, is held until a person approves it on a card; the decision is written to `config-changes.jsonl` before the change applies, and a failed write refuses the change. The control token, a paired phone and the app are never held. The route that answers the card is a human gate, and the switch that turns the hold off is itself a held change, so the credentials it applies to can neither answer nor lift it. On by default.
**Why:** The human gates stop an agent approving work or answering a card, but every one of them can be loosened through a configuration write — `permissionMode` or always-ask rules on an agent, a project's mode, a routine whose prompt is `/mode <name>`, `approveReviewPassedRuns` and the autonomy dial — and listing those fields one by one is a list that goes stale. Holding the whole `configure` scope, read off the classification every route already carries, covers a route or field added later; keying on the credential rather than the route keeps the person's own calls unslowed.
**Evidence:** `ConfigChangeGate`, `HeldConfigChanges`, `ConfigChangeEndpoints.refusal`; `ConfigChangeGateTests` walks every route against every credential.
**Status:** holds — closes, while the hold is on, the open ends named in the two entries above (`POST`/`DELETE /v1/agents` with no card; routine prompts and `permissionMode` open to the operator token). A routine that already exists is still fired by the operator token with `POST /v1/routines/{id}/run`; what it sends was approved when it was written.

## [2026-11-17] A permission mode changes by slash command only for the person
**Kind:** rule
**What:** `/mode <name>` in a chat is run only when the person sent it: the app's input, a card they answered, or a message sent with the control token or from a paired phone. From a routine (every trigger, Run now included) or from a workflow node or subscribed event it is refused in the chat and not delivered. The operator token may still fire an existing routine with `POST /v1/routines/{id}/run`. No other chat command is restricted by origin.
**Why:** The chat ran whatever text it was sent as typed, so the mode gate on the API had two ways round it: a routine whose prompt is `/mode <name>`, and a workflow node with that prompt. Deciding on where the text came from, at the one place the command runs, closes both without listing callers. Firing a routine stays open because its prompt was written by the person or approved on a card, and it can no longer change a mode; holding every firing on a card would make scheduled work an agent starts wait on a person for nothing. `/model`, `/effort`, `/thinking`, `/fast`, `/clear`, `/compact`, `/loop` and `/goal` change cost or the conversation, not whether the agent asks, so they run for a routine as before.
**Evidence:** `ChatMessageOrigin.commandRefusal`, `ChatViewModel.runPermissionModeCommand`; `ChatMessageOriginTests`. `message_agent`, broadcast and `/delegate` text goes to the runtime behind a `[sender]:` prefix through `Orchestrator.send`, never through the chat's command parser, and a subscribed event is formatted behind `[Event: …]`, so neither ran commands before this.
**Status:** holds — narrows the open end in [2026-11-17] An agent's configuration change over the API is held, keyed on the credential: a routine fired by the operator token no longer reaches the permission mode.

## [2026-11-17] Secrets in a command line or URL are redacted by one best-effort rule; real secrets go to the keychain
**Kind:** rule
**What:** Anything that shows an MCP server's command line or a URL to someone deciding about it — the configuration-change card and its log, pack inspection, `GET /v1/mcp-servers` — passes it through `SecretRedaction`, which hides a value by the name beside it (the same name rule the card uses for JSON fields) or by its place (after `Bearer`, before a URL's `@`). It is documented as best effort and never as complete. An outbound webhook's signing secret is stored like a connector's env values: in the keychain through `ConnectorSecretStore`, the file accepting a plain `secret` once and being rewritten without it.
**Why:** A second list of "secret-looking" names would drift from the first, and a redactor that claimed completeness would be believed. The only place a secret is reliably hidden is one where the value is never shown at all — an env value, a header value, a keychain item — so the redaction is a safety net and the docs point there. The file stays the way to set a webhook secret because the webhook list is edited by hand and has no other surface.
**Evidence:** `SecretRedaction`, `ClaudeMCPServerEntry.redactedSummary`, `OutboundWebhooks.load(from:secrets:)`; `SecretRedactionTests`, `OutboundWebhooksTests`.
**Status:** holds — the Settings and agent-editor views still show a server's command line as written, to the person who wrote it. A removed webhook's keychain item is not cleaned up.

## [2026-11-17] The hold on an agent's API changes covers permissions and settings, not everyday work
**Kind:** decision
**What:** A control API call made with the operator token or a scoped token is held for a person only when its route changes what agents are allowed to do or what Kiteloop does unattended: the team and an agent's configuration, project and app settings, MCP servers, autopilot, the coordinator's refill and scheduling, routines, device registrations and a pairing claim. Backlog item edits, template stamps, memory, shared context, memory notes, knowledge files, chat deletion and project reorder, pin and close apply at once and still need the `configure` scope. Each route says which it is in `ControlRoute.changesConfiguration`, a switch with no `default`.
**Why:** Holding the whole `configure` scope stopped an agent every time it wrote a memory fact or edited a backlog item, which is its ordinary work and loosens no approval. A route added later is still covered: it does not compile until it is classified, so the choice is made by a person rather than by the scope it happens to need.
**Evidence:** `ControlRoute.changesConfiguration`, `ManagementRoute.changesConfiguration`, `ConfigChangeGate`; `ConfigChangeGateTests` pins the held set against every route and credential, and that a held route always needs `configure`.
**Status:** holds — narrows which routes [2026-11-17] An agent's configuration change over the API is held, keyed on the credential covers; its credential rule, log and human gate stand unchanged.

## [2026-11-17] A read-only agent holds one app-kept read token, and a revoke rotates it
**Kind:** decision
**What:** An agent whose `controlAccess` is `read` is spawned with a `read` scoped token in place of the operator token. The app mints it in process on the first such spawn, into the store `/v1/tokens` lists, under the name `Kiteloop read-only agents`; every later spawn reuses it from `~/.kiteloop/agent-read-token` (`0600`). Revoking it cuts off every session holding it and the next read-only spawn mints another. If it cannot be had the agent gets no credential, never the operator token. An absent `controlAccess` is the operator token; a value the app does not know is `read`.
**Why:** A profile that says "only `GET`" and a tool list are instructions; the token is what the API checks, and the Watch agent held one that could do nearly everything. One shared token rather than one per agent or per spawn keeps the person's token list to a single recognisable row, and a read token names no agent anyway. Re-minting after a revoke keeps a revoke meaningful — the leaked value dies — without leaving a read-only agent permanently broken; the access itself is switched off on the agent. The plaintext has to be kept because the store holds only hashes, so it sits beside the operator token rather than anywhere a project's files or git could carry it.
**Evidence:** `AgentControlAccess`, `AgentReadToken`, `OperatorToolsKnowledge.readOnlyNote`; `AgentReadTokenTests` walks every non-`GET` route against the token's credential.
**Status:** holds — the token arrives in `KITELOOP_OPERATOR_TOKEN`, the variable existing profiles and `curl` lines already name. The agent still has `Bash`: the unauthenticated routes and anything else on the machine are outside what a control token decides.

## [2026-11-17] A pack is installed by a person in the app, whole or not at all, and brings nothing live
**Kind:** rule
**What:** Installing a pack is File > Install Pack… into one open project, answered by a person on a sheet that shows the plan; there is no control API route for it, for any token. One refused entry — a name the project already has, a link leaving the pack, a routine that could not be kept — refuses the whole pack. What is installed is inert: agents join the team stopped, routines are disarmed whatever the file says, and a connector's env and header values are dropped, names kept. An agent that asks for Operator tools, or for a permission mode that is not the project's default, gets it only after the confirmation has said so on a line of its own. Files are copied into the project; the app keeps no reference to the pack folder.
**Why:** A pack is someone else's setup, and the person reading the confirmation is the only check on it, so nothing may happen that the text did not say and nothing may run before they look again. Calling out every mode that differs from the project's, rather than every looser one, needs no ranking of modes to be kept right. All or nothing because the setup export has no per-entry apply to reuse, and half a pack — a routine without its agent — is harder to reason about than none.
**Evidence:** `PackInstallPlan`, `ProjectSession.installPack`; `PackInstallPlanTests` — `testARoutineThePackMarksArmedIsInstalledDisarmedAndTheAccountSaysSo`, `testNoConnectorValueIsTakenFromThePack`, `testAnAgentAskingForOperatorToolsIsCalledOutOnItsOwnLine`, `testANameTheProjectAlreadyHasIsRefusedAndNothingIsCopied`, `testCopyingWritesFilesOfItsOwnAndNeverALinkToThePack`.
**Status:** holds — no uninstall; the sheet and the team, routine and connector writes behind it are compiled, not tested. A secret written into a connector's command line or URL is installed as written, shown redacted. A copied agent package's `knowledge/` files sit under `.kiteloop/agents/` but the agent joins as an inline team entry carrying its prompt only, as a catalog hire does.

## [2026-11-17] A routine is in a chain once, and an unseen chain is everything since the last outside cause
**Kind:** rule
**What:** Every routine turn carries the routines that led to it. An event its agent raises or a folder change made while it runs fires a routine not yet in that chain and refuses one that is; a prompt that waited in a busy agent's queue is followed into the turn it gets. Where a cause falls inside no turn the runner saw, the routines that fired on a trigger in the project since a schedule, Run now or a webhook last fired one there are taken for one chain, and a routine in it is refused once another has fired after it.
**Why:** Refusing everything a routine's turn did stopped loops and also the chain a person builds on purpose — a scheduled routine whose result another routine waits on. No count separates the two; whether a routine comes round twice does, and the longest chain is then every routine once. A cause nobody placed may still be a routine's, by an agent it asked or a process it left, so the unseen case assumes the worst about what led to what — but only between different routines: one routine fired repeatedly by a folder or an event cannot be told from the outside world doing it, refusing that would end the use the trigger is for, and the budgets bound it.
**Evidence:** `RoutineLoopGuard`, `RoutineTurnWindows`, `QueuedTurn`, `RoutineRunner.admits`; `RoutineCauseTests`, `WatchedFolderTests`, `QueuedTurnTests`.
**Status:** holds — one routine re-firing itself through a path nobody followed is bounded by the budgets alone, and not at all with none set; the chains and the count of who fired are in memory and start empty after a restart; an event whose subject is a backlog item is never placed in a turn; a prompt queued behind a turn is still charged to the chat, not the routine.

## [2026-11-17] A pairing code only asks; the person's Allow on the Mac issues the token
**Kind:** rule
**What:** `POST /v1/pair` with a code on offer suspends until the person allows or declines the named device on the pairing sheet; the paired-device token is issued on Allow and at no other point. A second request for a code that already has one waiting ends both and withdraws the code. A code not on offer is refused without showing the person anything.
**Why:** The route takes no bearer token and a paired token is the person's own credential, so the code was the whole defence — and every caller reaches the server over loopback, the phone included (through the forwarder, a separate process), so an agent on the Mac cannot be told from the phone by its address. A person's answer is the one thing such a caller cannot supply. Ending both requests on a contested code keeps a caller that raced the phone from being the one the person allows by mistake.
**Evidence:** `PairingRequests`, `ControlDeviceTokens.isOnOffer`, `KiteloopControlServer.claimPairingCode`; `PairingRequestsTests`. Already true before this: the code is 32 random bytes, exists only while the sheet is open, is single-use, and is kept in memory as a hash; device tokens are stored as SHA-256 only; the access log records no body.
**Status:** holds — it does not cover what a control token does not decide: an agent with `Bash` runs as the same user and can read `~/.kiteloop/control-token` or write `~/.kiteloop/control-devices.json` directly.

## [2026-11-17] One refusal decides a routine's, an agent's and a project's budget
**Kind:** rule
**What:** A day or month budget on a routine, an agent or a project is an `OwnedSpendBudget`: the owner says which spend-ledger rows count (the routine's id, the agent's id, the project's root path), and `refusal(spentUSD:)` is the only place that decides a budget is spent. Each one that is set applies beside the daily budgets, which are untouched; none refuses a person — a typed message, Run now, a run a person starts. A new kind of owner is a new `Owner` case, not a new check.
**Why:** The routine's budget had its own refusal; an agent's and a project's written beside it would have been three comparisons free to drift apart in what "at the ceiling" means and in what they tell the operator. The project's new budget is a separate field from the autopilot's `budgetUSD` because that one also bounds a session and pauses a run in flight, and reinterpreting it would have changed projects that already rely on it.
**Evidence:** `OwnedSpendBudget`, `SpendBudget.edit`, `ProjectSpendBudgets`; `OwnedSpendBudgetTests` covers each owner's window, the refusal per level and combined. An autopilot run's cost is one ledger row under its worker, so a reviewer's budget does not count its share of runs.
**Status:** holds

## [2026-11-17] A person's Stop is not another agent's to undo, and it outlives a relaunch
**Kind:** decision
**What:** An agent stopped from the sidebar or `POST /v1/agents/stop` is recorded as stopped by the person (`.kiteloop/stopped-agents.json`, by agent id) until any start gives it a session again. A message from another agent — `message_agent`, a broadcast, `/delegate`, a debate turn — does not start it: the sender is answered with the agent's name and that the person stopped it, and the line is shown in the sender's chat. What the person does or set up starts it: their own message, a routine whatever fired it, a workflow node or an event subscription, `/goal` and `/loop`, and an autopilot run, which starts a worker or reviewer with no session instead of refusing. Who is asking is `ChatMessageOrigin`, which gained `teammate`; no second notion of origin exists.
**Why:** Before this only a chat send restarted a stopped agent; every other sender got an empty stream and reported "(no response)" with a log line, and the autopilot refused. Stop is the one thing the person does to an agent's process on purpose, so it has to mean the same to every sender, and a sender that is refused has to be told. The record is kept on disk because opening a project gives every agent a session, so without it a relaunch would hand a stopped agent to the first teammate that messaged it. Only the person's Stop is recorded: a restart, a run moving the agent to a worktree and a watchdog end sessions too and are not decisions.
**Evidence:** `StoppedAgents` and `StoppedAgentsTests` (core); `Orchestrator+StoppedAgents.swift`, `OrchestratorStoppedAgentsTests`.
**Status:** holds — a workflow an agent started with a tool is not told apart from one the person started, so its nodes start a stopped agent too; an agent with no session that the person did not stop (a failed start, a watchdog) is still answered "(no response)".

## [2026-11-17] A part of the first turn is measured, reported or unmeasured — never estimated
**Kind:** rule
**What:** `firstTurn` sizes only text Kiteloop writes itself: the composed prompt, the operator-tools note and the JSON its tool bridge answers `tools/list` with. An MCP server a session has started is `reported` with the state and tool names the CLI gave and no size; a server no session has started, and the CLI's own prompt and tools, are `unmeasured` with a reason. The servers listed are the ones a session is started with, not the ones the agent's `mcpServers` allows.
**Why:** The CLI's init line carries tool names and no schemas, so any size for a server would be invented. Every configured server is handed to the session whatever the agent's list says — the list only allows tools — so its schemas are in the context either way.
**Evidence:** `FirstTurnCost`, `AgentFirstTurn`, `ConnectorStatus.fromInitPayload`, `ClaudeCodeCLIRuntime.appendMCPConfigArguments`; `FirstTurnCostTests`.
**Status:** holds — extends [2026-11-17] What a configuration costs before its first turn is reported in bytes, not tokens.

## [2026-11-17] The configuration change log lives in the app's directory, chained by hash — out of the way, not tamper-proof
**Kind:** decision
**What:** Every decision on a configuration change an agent asked for — over the control API or through its own `hire_agent`/`fire_agent` — is one line of `~/.kiteloop/config-changes.jsonl`, naming its project, and no longer a file under `<project>/.kiteloop/`. Each line carries the SHA-256 of the line before it. The line is written before the change applies on both paths, and an approval that cannot be written is refused. A card whose call ended unanswered is logged `abandoned`.
**Why:** The log sat among the files the agents it records are asked to edit, so an agent with Write could change it as ordinary work. Moving it removes that easy path and nothing more: an agent with Bash runs as the same user and reaches `~/.kiteloop` too, so no placement on the same machine makes it tamper-proof, and the docs say so. The hash chain is evidence, not prevention: an edit or a removal in the middle breaks the link at the next line, while a log cut short at its end or rewritten whole with recomputed hashes still chains. Anything stronger needs a key or a store the agents' user cannot reach, which is a different item.
**Evidence:** `ConfigChangeLog.append`, `ConfigChangeLog.firstBrokenLine`, `TeamChangeCards`; `ConfigChangeLogTests` pins what the chain shows and what it does not.
**Status:** holds — nothing in the app reads the chain yet; `firstBrokenLine` is there for a person or a later check. A project's earlier log file is left in place and not migrated.

## [2026-11-17] A held configuration change outlives its request; approval applies it and the asker reads the outcome
**Kind:** decision
**What:** A change held for a person no longer depends on the caller's connection. When the person approves, the server writes the log line and then runs the call itself, whether or not the caller is still there; what it answered is kept in memory and read by `GET /v1/config-changes/{id}`, and `GET /v1/config-changes` lists what the calling credential asked for so a caller cut off before it learned the id can find it. Only the credential that asked — a scoped token by its id, not its name — or the person reads a change; to anyone else it is a 404. Answered changes are bounded by the app event feed's capacity and dropped at a restart; a card still waiting at an orderly quit is logged `abandoned` and never applied.
**Why:** An agent's HTTP client gives up after about two minutes and a person may take longer, so answering the card after that only logged `abandoned` and the agent had to ask again, filing a second card. The approved call is exactly what the person read on the card, so applying it without the caller changes nothing about what was consented to. The id is found by listing rather than sent in an early response header because `HTTPServer` writes status, headers and body in one piece: a held response has nothing to send until it is answered. The read is keyed on the credential because the outcome carries the handler's response, which is what that caller — and no other token — would have been sent.
**Evidence:** `HeldConfigChanges.answer`, `ConfigChangeReader`, `ConfigChangeReport`, `ConfigChangeEndpoints.held`; `HeldConfigChangesTests`, `ConfigChangeReportTests`.
**Status:** holds — supersedes "answering a card whose caller hung up applies nothing" in [2026-11-17] An agent's configuration change over the API is held, keyed on the credential. The operator token is one credential shared by every agent with Operator tools, so they can read each other's changes. A crash or force quit drops waiting cards without a log line.

## [2026-11-20] A follow-up an agent sets belongs to a routine a person armed
**Kind:** decision
**What:** `follow_up` — an agent asking to be sent a note later — works only inside a routine's turn. The follow-up is that routine's: sent only while the routine is armed, refused by the budgets that would refuse the routine, charged to it, and dropped when the routine is. No template lists the tool; an agent has it when a person adds it to that agent's tools.
**Why:** A follow-up is an agent arranging its own future turn, and a turn that can arrange the next is a loop with no person in it. Tying it to a routine means every such turn is under something a person switched on and can switch off, with a ceiling already on it, and needs no new setting or count.
**Evidence:** `RoutineFollowUp`, `RoutineRunner.setFollowUp`, `ChatViewModel.noFollowUpHere`; `RoutineRunnerTests` (disarmed lapses, budget refuses), `KiteloopControlServerRoutinesTests` (refused outside a routine's turn).
**Status:** holds — a person chatting with an agent cannot have it set a follow-up; that would need its own arming.

## [2026-11-20] A webhook delivery is kept before it is a turn; a watched folder's change is not
**Kind:** decision
**What:** A call of a routine's webhook is written to `routine-inbox.json` first. It waits for an agent that cannot be reached, every delivery waiting is answered by one turn, and a delivery its sender names twice is taken once, remembered for as long as the ledger keeps a run. Events and watched-folder changes do not go through the inbox.
**Why:** A webhook comes from outside and its body exists nowhere else, so refusing it lost it. A folder change made while a routine's turn runs in the project is taken for that turn's own doing — a watcher cannot say who changed a file — and is refused so a routine cannot fire itself; holding such a change to replay after the turn would undo that.
**Evidence:** `RoutineInbox`, `RoutineRunner.drainInbox`; `RoutineInboxTests`, `RoutineRunnerTests.testAHookFiringWithNobodyToSendToWaitsAndIsSentWhenItsAgentCanBeReached`.
**Status:** holds — a delivery whose routine names an agent that does not exist waits for ever, as a scheduled occurrence does; it shows as `waiting` on `/health`.

## [2026-11-20] A rehearsal stops before the model
**Kind:** decision
**What:** Rehearsing a routine looks for its agent, asks its budgets, runs its check and shows the text the agent would be sent. It starts no turn, so it does not show what the agent would answer.
**Why:** A turn cannot be run "without sending anything": the agent's tools act. What can be shown without side effects of the agent's is everything up to the turn, which is also where most routines fail — a closed project, a spent budget, a check that prints nothing.
**Evidence:** `RoutineRunner.rehearse`, `RoutineRehearsal`; `RoutineRunnerTests.testARehearsalSaysWhatWouldBeSentAndSendsNothing`.
**Status:** holds — the check itself is run, so a check with side effects has them in a rehearsal too.

## [2026-11-23] Services and Models are split by area folder
**Kind:** rule
**What:** A file under `Services/` or `Models/`, in the app or the package, lives in its area's folder — Agents, Autopilot, Backlog, Chat, Control, Coordinator, Foundation, Git, Memory, Metrics, Projects, QA, Routines, Settings, Workflow — and its test sits in the folder of the same name. The layer folders stay on top, so the layering and reachability gates read the tree as before.
**Why:** The two `Services` folders held 87 and 139 files side by side, and the only boundary anything enforced was the layer order. The areas are the units the package is to be split into targets by, and a boundary nobody can see in the tree is not one anybody keeps.
**Evidence:** Measured by type references before the move: in the package, 15 pairs of areas named each other's types, each by one to six types; in the app every area reached every other. 291 source files and 261 tests moved, the path-keyed baselines rekeyed with only the path changed; 6,336 tests, 3,206 package tests and 16 gates pass.
**Status:** holds — the areas are folders only; nothing yet stops one from reaching into another.

## [2026-11-23] The package is one target per area behind an umbrella
**Kind:** decision
**What:** `KiteloopCore` is fourteen targets — Foundation, Settings, Agents (with Chat), Workflow, QA, Memory, Backlog, Git, Autopilot, Metrics, Routines, Projects, Coordinator, Control (with Push) — that share one source root and each list the areas they may name. A `KiteloopCore` target re-exports them, so the app and the tests import one module as before.
**Why:** Folders showed the areas but let any file reach any other. As targets, a reference from a lower area to a higher one fails to build. Sharing the source root keeps the layer folders the layering and reachability gates read, and the umbrella keeps every existing `import` true.
**Evidence:** Twenty files changed area first, so that no type pointed up the order; one extension the Git area added to the grounding check moved into the check's own file, the push key's settings left the APNs client, and the `/mode` test moved from the control access rules to the chat type; one declaration became `package`. 3,206 package tests and the app's test build pass.
**Status:** holds — the app target is still one module; Chat and Agents are one target because their models name each other.

## [2026-11-24] A worktree is removed only when nothing would be lost, and what cannot be read is kept
**Kind:** rule
**What:** Kiteloop lists every worktree git has registered for a project, not only its own, and removes one only when it is clean and every commit on its tip is already on the base. A worktree git could not read is kept, not removed. A removal reads the worktree again as it happens, forces nothing, and keeps the branch. The app's checkout of the backlog branch is kept by a rule of its own.
**Why:** The app swept the worktrees it made and saw none of the ones made by hand, which piled up. A tidy-up that can lose work is worse than the clutter, so the rule errs toward keeping: not knowing what a tree holds is not knowing it holds nothing, and a list a person looked at a minute ago is not what should decide a deletion.
**Evidence:** Run read-only against this repository: 38 worktrees, 35 removable, 2 kept — a hand branch with one commit never merged, and the backlog checkout, whose branch has 203 commits the base lacks. `WorktreeInventory`; `WorktreeInventoryTests`.
**Status:** holds — the backlog checkout was first kept only because its branch is ahead of the base; it now has its own rule, so it stays kept in a project whose backlog branch happens to be merged.

## [2026-11-24] A Seatbelt profile around the agent process breaks Swift builds inside it
**Kind:** disproven
**What:** ADR-0003 chose a `sandbox-exec` profile around the spawned `claude` process as the next increment and called it ready to build without more research. A process that is already sandboxed cannot apply a second sandbox, and SwiftPM applies one to every manifest it evaluates, so `swift build` and `swift test` fail inside an agent wrapped this way — with any profile, even one that allows everything.
**Why:** An agent in a Swift project builds and tests as its ordinary work, so the wrapper would cost the thing the run is for. The profile also has to deny renames as well as reads: a file whose reads are denied can be moved to another name and read there.
**Evidence:** Under `sandbox-exec -p '(version 1)(allow default)'`: `swift package dump-package` and `swift build` both fail with `sandbox-exec: sandbox_apply: Operation not permitted`; `swift build --disable-sandbox` completes; a nested `sandbox-exec` exits 71. With a `deny file-read*` on one file, `cat`, `cp`, `ln` and a Python `open` are refused in child processes, and `mv` succeeds. Swift 6.4, `claude` 2.1.325 (which itself starts under the profile).
**Status:** holds — ADR-0003's first increment needs another mechanism, or a way to pass `--disable-sandbox` into every build an agent starts; taking secrets out of files and the environment an agent can read does not depend on either.

## [2026-11-27] Kiteloop's credentials live in the login Keychain
**Kind:** decision
**What:** The control, operator and read-only-agent tokens and the provider API keys are Keychain items (service `ai.kasatkin.kiteloop`, account the path each used to be a file at, so two homes keep two sets). Only the app installs the Keychain; a test run or a tool keeps the files. A file an earlier version left is moved in on first read.
**Why:** Every agent the app spawns could read the files, and the control token answers human gates. A Keychain item is handed without a prompt only to the program that wrote it. The cost is accepted: a script can no longer `cat` the token, an SSH session cannot be asked at all, and a build signed ad hoc is a different program after each rebuild, so it is asked again.
**Evidence:** `SecretSlot`, `KeychainSecrets` (`Kiteloop/KiteloopCore/Sources/KiteloopCore/Services/Foundation/SecretKeeping.swift`); `SecretSlotTests` round-trips the real Keychain. That `security`, run by an agent, is stopped by the prompt is the Keychain's documented behaviour and was not exercised here.
**Status:** holds


## [2026-11-27] The control server is one file per area, each with its own routing type
**Kind:** rule
**What:** `KiteloopControlServer.swift` keeps the listener, auth, the dispatcher and the stored state. Each area's handlers are an extension in `KiteloopControlServer+<Area>.swift`, reached through that file's `…Endpoints` type, which the dispatcher constructs. A handler another file calls is internal; one only its own file calls stays private.
**Why:** The file was the most-edited in the repo, so every endpoint change read and collided on all of it. The routing type is not decoration: the reachability gate counts a `Services` file as used only when another file names a top-level type it declares, so a file of extensions alone reads as dead code.
**Evidence:** 6,763 lines before, 1,205 after, across 13 area files; `python3 quality/bin/gate.py` failed reachability on all 13 until each declared a type the dispatcher uses. Eight handlers over the complexity ceilings were split in the same change.
**Status:** holds

## [2026-11-27] An agent's MCP secrets are kept in the Keychain, and only the catalog's keys count as secrets
**Kind:** decision
**What:** A value typed into the MCP authorization card goes to the Keychain under the config file, server and name it belongs to; the agent's `mcp.json` holds a placeholder, and the session's own copy of the config carries the real value. On project open, plain-text values are moved the same way, but only under the names the project's MCP catalog asks a person to type.
**Why:** The file sits in the project, where every agent can read it and a commit can pick it up. Treating every env value as a secret, as the app-wide servers do, would blank settings a person wrote into a shared file on purpose. Stripping secret-looking variables from an agent's environment was considered and declined: a name pattern removes what agents need and misses what is named plainly.
**Evidence:** `AgentMCPSecrets` (`Kiteloop/KiteloopCore/Sources/KiteloopCore/Models/Settings/AgentMCPSecrets.swift`), `ClaudeCodeCLIRuntime.writeAgentMCPConfig`, `ProjectSession.keepMCPSecrets`. The session's agent can still read its own server's key, because the server process is handed it; a key already committed stays in the repository's history.
**Status:** holds

## [2026-11-29] A reviewer that cannot use tools is handed the evidence, never told where it is
**Kind:** rule
**What:** When an autopilot reviewer's runtime cannot use tools (Copilot, Ollama — `RuntimeKind.canUseTools`), its prompt carries the run's diff, the item's detail file, the files its verify and Validation name and the verify Kiteloop ran, cut to `ToollessReviewEvidence.defaultBudget` characters with the cut named on a `truncated:` line, and every instruction to read the tree or run a command is reworded. A tool-capable reviewer's prompt is unchanged.
**Why:** The ordinary prompt only says where the branch is checked out. A runtime with no tools cannot read it, so its verdict was about a diff it never saw, and under the `land` autonomy that verdict merges. The budget is a constant because the bridge does not report the model's input limit.
**Evidence:** `copilot-bridge-extension/README.md` (Limits); `BacklogAutopilot.toollessReviewerNodePrompt`, `ToollessReviewEvidence`.
**Status:** holds

## [2026-11-29] An outcome's judged status moves only by a person's approval; a computed one is read off its evidence
**Kind:** decision
**What:** A hypothesis's or deliverable's status changes only through `POST /v1/outcomes/proposals` and an approval, which is a human gate; `PATCH /v1/outcomes` naming `status` is 409. A test case's and a metric's status is computed on every read and never stored. A metric is `stalled` after 3 equal readings in a row, `regressed` when its latest reading is worse than the best one before it, `start` included, and a guard is only ever `onTrack` or `regressed`. A hypothesis's `positiveWhen` is fixed once it leaves `open`.
**Why:** An agent that could set "supported" or "shipped" would be grading its own work; a number that is only ever written can only be read one way. A three-reading window is the smallest that tells holding from noise; measuring a fall from the best reading rather than the last one keeps a metric that gave back half its gain from reading as on track.
**Evidence:** `OutcomeStatus`, `OutcomeShape`, `OutcomeProposals` (`Kiteloop/KiteloopCore/Sources/KiteloopCore/Services/Outcomes/`); `OutcomeStatusTests`, `OutcomeBookTests`.
**Status:** holds

## [2026-11-29] The review gate that lands a run lands its outcome proposals
**Kind:** decision
**What:** Outcome proposals an agent files with `set_outcome` carry the run they came from. When that run lands through the review gate on its own — `done` with `approveReviewPassedRuns` on — they are approved, recorded as `by: "review gate"` with the run id; when it is blocked or cancelled they are rejected with the reason; any other ending leaves them for a person. The reviewer is handed them beside the diff and told an unsupported one is blocking.
**Why:** A project that already lets the gate merge code without a person has made that call for the work; a status claim about the same work is no larger a step, and leaving it pending would let the outcome lag the code it describes. Where a person approves runs, they approve the claims too. A proposal from a run that failed rests on work that did not land.
**Evidence:** `OutcomeRunSettlement`, `OutcomeBook.settle`, `OutcomeAgentTools.reviewBlock` (`Kiteloop/KiteloopCore/Sources/KiteloopCore/Services/Outcomes/`); `BacklogAutopilot.settleOutcomeProposals`; `OutcomeRunToolsTests`.
**Status:** holds

## [2026-11-30] A job runs only what is committed, and an agent cannot start one
**Kind:** rule
**What:** A `flow:job` item's command is read from its detail file as committed on the checked-out branch, never the working copy. An agent may propose a job item, but it is always filed as a draft, and starting one by hand (`POST /v1/jobs/start`) is a human gate; only a project at Land autonomy starts a ready job unattended.
**Why:** A job runs an arbitrary shell command for hours with nobody watching. Reading the committed file means what runs is what could be reviewed, not an edit an agent's run made a minute earlier, and an agent able to file and start its own job would be approving its own unattended command.
**Evidence:** `JobRepository.committedSpec(detail:)`; `JobRoute.answersForThePerson`; the draft gate in `CoordinatorQueueRefill.gate`; `JobRunnerTests.testTheCommandIsTheCommittedOneNotAnEditSince`.
**Status:** holds

## [2026-11-30] A project runs one long job and one short job, classed by timeout
**Kind:** decision
**What:** A `flow:job` item is short when its committed `timeout:` is at or under the project's `shortJobMaxMinutes` (default 30); with no timeout, or a longer one, it is long. A project runs at most one of each at a time; two of a kind queue. The class is fixed at the start and recorded in the job's state file, so a limit changed mid-run moves no running job. `shortJobMaxMinutes: 0` is one job at a time. Two jobs' verifies may run side by side, but their commits go through one queue.
**Why:** With one job per project, a five-minute probe waited behind a lint pass of more than an hour. The timeout is the one thing a job's author already states about its length, and a job with none is taken at its worst. Two long passes at once would contend for the same disk and CPU the slot limit exists to protect; two commits at once race for the repository's index.
**Evidence:** `JobSlots`, `JobLandingQueue` (`Kiteloop/KiteloopCore/Sources/KiteloopCore/Services/Autopilot/Jobs/JobSlots.swift`); `JobRunner.launch`; `JobSlotsTests`; `JobRunnerTests.testALongAndAShortJobRunTogetherAndASecondOfAKindWaits`.
**Status:** holds

## [2026-11-30] A named project's root is a state folder inside the folder it works in
**Kind:** decision
**What:** A second project over a folder lives at `<folder>/.kiteloop/projects/<name>`; that path is its identity and holds its whole state, and `ProjectFolder.working` maps exactly that path to the folder at every child-process start (the subprocess seam, the agent CLI, jobs, the verify shell) and for the folder's own files. Its branches and refs are `kiteloop-<name>/…`.
**Why:** About 440 production references key a project by its path and about 60 rebuild one from a path. A distinct real path keeps every ledger, the Portfolio and the control API apart with no change, and a site that was missed sees an empty folder rather than the other project's state; a `path#name` id threaded through every service would have leaked silently wherever it was missed.
**Evidence:** `docs/adr/0006-several-projects-in-one-folder.md`; `ProjectFolder` (`Kiteloop/KiteloopCore/Sources/KiteloopCore/Models/Foundation/ProjectFolder.swift`); `ProjectFolderTests`; `KiteloopControlServerProjectsOpenTests.testANameOpensASecondProjectOverTheSameFolder`.
**Status:** holds

## [2026-12-01] Files locked by agreement wait for a person through `approvalPaths`, not the retired `protectedPaths`
**Kind:** decision
**What:** A project's `approvalPaths` (default `["**/PREREG*.md"]`) are globs whose change keeps a review-passed run at the approval gate even when the project approves its own runs; nothing is refused. A new key rather than the retired `protectedPaths`, which refused runs unless an item claimed the path with `touches:`.
**Why:** With `approveReviewPassedRuns` on, two edits to locked pre-registrations merged with nobody involved. A reviewer can pass such an edit on its merits and still be wrong to. Reusing the old key would let a stored empty list from the old setting switch the new default off.
**Evidence:** `ApprovalPaths` (`Kiteloop/KiteloopCore/Sources/KiteloopCore/Services/Autopilot/ApprovalPaths.swift`); `BacklogAutopilot.gateMayClearItself`; `ApprovalPathsTests`.
**Status:** holds

## [2026-12-01] Kiteloop's run notes are set aside around a merge, not committed
**Kind:** decision
**What:** When a merge's branch changes a backlog file that holds Kiteloop's own uncommitted edits, and only backlog files are in the way, the edits are kept, the files restored to `HEAD`, the merge run, and the edits merged back three ways (a union for a detail file). Anything else dirty in the way still refuses the merge.
**Why:** The refusal ("working tree not clean") was cleared by hand, again and again over a three-day unattended run, by exactly this sequence. Committing the notes instead moved the problem to a merge conflict, because the branch edits the same detail file.
**Evidence:** `BacklogNotesAside` (`Kiteloop/KiteloopCore/Sources/KiteloopCore/Services/Git/BacklogNotesAside.swift`); `WorktreeManager.setAsideBacklogNotes`; `BacklogNotesAsideTests`.
**Status:** holds

## [2026-12-01] A job whose last run failed is never started again automatically with the same command
**Kind:** rule
**What:** The autopilot does not start a job whose last run failed, timed out, was lost or was cancelled while its `run:` is the command that ran; a person may, and a changed command is a new job. Blocked-item triage skips jobs, and a failed job's item found `active` is blocked again.
**Why:** A 1.4-hour job whose verify failed was started again on a project reload and had to be cancelled; the same command fails the same way, and its cost is hours, not a retry.
**Evidence:** `JobSupervision.mayStartOnItsOwn`; `JobRunner.reblockFinishedFailures`; `CoordinatorBlockedTriage.signals`; `JobSupervisionTests`.
**Status:** holds

## [2026-12-01] The scheduler's loop is rebuilt by a watchdog, not trusted to stay alive
**Kind:** finding
**What:** After relaunches the run scheduler was seen switched on with ready items and no new decision until scheduling was switched off and on. The cause was not found: the scheduler's info lines are not kept by the unified log. A watchdog now rebuilds the loop when it has not looked for two check intervals with no run of its own really running, frees slots no run backs, logs at error level and counts it in `rearms`.
**Why:** Switching off and on did nothing but rebuild the loop, so rebuilding it is the fix that is known to work; the error line and the count are what will find the cause next time.
**Evidence:** `SchedulerWatchdog`; `CoordinatorRunScheduler.rearmIfDeaf`; `~/.kiteloop/coordinator-starts.jsonl` shows a 34-minute gap after the 2026-11-30 07:52Z launch.
**Status:** holds

## [2026-12-22] A streamed reply is rendered and laid out by its changed tail
**Kind:** finding
**What:** Each streamed chunk re-rendered the whole reply's markdown (every fenced block through highlight.js), replaced the whole of the text view's storage and laid all of it out, so a reply cost its length squared. A reply is now cut into blocks at blank lines outside code and tables, each cached by its text; the storage is edited from the first character that differs; the bubble's height is measured once per text and width; and a code block the stream has not closed is drawn plain until it closes or the stream ends.
**Why:** Blocks are cut by the scan the renderer itself walks, so the cached render equals the whole one by construction rather than by a second parser agreeing with the first. The open code block goes without its Copy Code attribute because that value is the block's whole text and would differ on every character with every chunk. The text is put through `fixAttributes` before it is compared with the storage: a storage widens an edit of unfixed text to everything it has to fix, and the edit for one appended line came back as the whole reply until it was.
**Evidence:** Measured outside the app on a 21,000-character reply with the highlighter stubbed out: one appended line cost 17ms to render and 17ms to lay out before, 1ms and 4ms after. `MarkdownRenderer.blocks(of:)` and `render(_:isDark:cache:isStreaming:)`; `NSTextStorage.setKeepingCommonPrefix`; `StreamedReplyRenderingTests.testAGrownReplyEditsAndLaysOutOnlyItsTail`, `StreamedReplyRenderingTests.testEveryPrefixStreamedThroughOneCacheEqualsItsWholeRender` and `testAChunkRendersOnlyTheBlockItLandedIn` (200 paragraphs: at most 800 block renders, against 40,200 before).
**Status:** holds

## [2026-12-22] The 33ms streaming flush stays a constant
**Kind:** disproven
**What:** Pacing streamed writes off "the last render finished" instead of a fixed 33ms was proposed and not built. Under load the writes are already paced by the render: the main thread is busy rendering, chunks queue behind it, and when it returns the first writes and the rest are left owed for the next write. The constant only caps how often a fast render is asked to run.
**Why:** A run-loop observer to detect a finished pass would add a mechanism that changes nothing in the slow case, which was the case it was proposed for.
**Evidence:** `ChatViewModel.appendAssistantText` — a chunk inside the window sets `pendingFlush` and returns.
**Status:** holds

## [2026-12-22] A hitch is logged with the measured work that filled it
**Kind:** decision
**What:** The places known to do real work on the main thread wrap it in `MainThreadWork.measure`; the health monitor drains the totals each time its probe returns, and a hitch's log line, the Health tab and `GET /health` name the work and the time none of it accounts for. Sites are leaves — one does not wrap another — so a hitch's shares add up to no more than the hitch.
**Why:** 105 hitches were logged in one week, the longest 6.8s, and not one line said what the main thread was doing, so the cause of a stall could only be guessed from the code. An unattributed hitch is itself the finding: it is somewhere no site covers yet, and MetricKit's hang diagnostics, now kept under `~/.kiteloop/diagnostics`, carry the call stack for those.
**Evidence:** `~/.kiteloop/.kiteloop/logs/kiteloop-2026-12-1*.log` and `-2*.log` (105 `Main thread hitch` lines, 15–21 December, nothing else beside them); `MainThreadWork`; `HealthMonitor.hitchLine`; `SystemDiagnostics`.
**Status:** holds


## [2026-12-23] A routine's turn that says nothing is a failure, sent once more
**Kind:** decision
**What:** A routine's turn that ends with no agent text, and with nothing waiting on the person, is recorded as `failed` with what the chat showed, and the firing is sent a second time. A second silence is final and the phone is told. Before, such a turn was a `started` run with a `finishedAt` and the phone got "<agent> finished — Done.".
**Why:** A session that did not start and a turn that ran were the same line in the ledger and the same notification, so the one case a person needs to hear about read as success. One more sending covers a session that died; a third would only repeat whatever refused the first two.
**Evidence:** `RoutineRunner.fire` and `failed(_:waitsOnPerson:)`; `PushRelay.turnFinished`, whose empty reply became "Done."; `RoutineRunnerTests.testATurnThatSaidNothingIsSentOnceMoreAndASecondSilenceIsFailedAndTold`.
**Status:** holds

## [2026-12-23] How late a routine may run is the routine's to say
**Kind:** decision
**What:** A daily routine missed while the app was closed is still sent however late, as before, unless its trigger carries `within` (minutes): then an occurrence found later than that is skipped, recorded with how late it was, and pushed. A push for such a routine waits for the network and expires at Apple after the same span. There is no default limit.
**Why:** "Late, not gone" is right for a morning brief and wrong for a note about a class that starts in half an hour, and only the person who wrote the routine knows which it is. The limit is one number they state, reused for how long the notice is worth delivering, rather than a second constant chosen here.
**Evidence:** `RoutineSchedule.minutesTooLate`, `RoutineRunner.take`, `RoutineNotice.keepFor`, `APNs.request(expires:)`.
**Status:** holds

## [2026-12-23] One day's change to a routine is a dated entry, not a second routine
**Kind:** decision
**What:** A trigger takes `dates`: a date mapped to a time of day for that date alone — whether or not `days` holds its weekday — or to `off`. The weekly pattern is left as written, and the search for an occurrence reaches a week further for each dated entry.
**Why:** A week with different class times was first handled by editing the pattern and adding a one-off routine, which then has to be remembered and undone. A dated entry expires by itself.
**Evidence:** `RoutineSchedule.dates`, `reach`, `RoutineScheduleTests` ("One date's change").
**Status:** holds

## [2026-12-23] A chat owns its CLI session id; nothing is kept under an agent's name
**Kind:** decision
**What:** The id the CLI reports on a turn's `result` is written to the open chat (`ChatSession.claudeSessionID`) and is the only thing a relaunch, a switch back, `/fork`, `/compact` and a restart resume. The project config's `agentSessionIDs`, keyed by agent name, is moved onto the chats once at project open and dropped. A routine's fresh chat is marked and is not the chat an agent reopens; an unattended run's session is never written to a chat. Before an id is passed to `--resume` the runtime is asked whether it still has it.
**Why:** Two records disagreed. The name-keyed map made same-named agents share a session and lost it on a rename, and every turn — a routine's, an autopilot run's — overwrote it. The per-chat field was written on the way out of a chat with the app's own process id, which the CLI has never heard of, so switching back resumed nothing.
**Evidence:** `ChatViewModel.adoptClaudeSessionID`, `sessionToResume`, `SessionStore.openSession`, `SessionStore.adopt(sessionIDsByName:agents:)`, `ClaudeSessionFiles`; `SessionOwnershipTests`, `ChatSessionOwnershipTests`.
**Status:** holds

## [2026-12-23] Context occupancy is the last call's, not the turn's sum
**Kind:** assumption disproven
**What:** `ContextOccupancy` is fed from the usage block on the last `assistant` line of the session's own conversation (`ResultPayload.closingUsage`), falling back to the `result` counters only where no such line was seen.
**Why:** The `result` line's usage is summed over every model call in the turn. On three real sessions the old figure read 3.6, 6.9 and 13.5 times the window's true contents, and auto-compact is triggered off the same number.
**Evidence:** `StreamEvent.assistantCall(inLine:)`, `ClaudeCodeCLIRuntime.noteOpeningUsage`, `ChatViewModel.contextUsage`.
**Status:** holds

## [2026-12-23] The hosted suite can run beside the open app, as a different app
**Kind:** assumption disproven
**What:** `scripts/run-unit-suite.sh --beside-app` builds the XCTest host with `KITELOOP_QA_SUFFIX=.tests` and does not refuse while Kiteloop is running. Without the flag the script refuses as before, and the `PreToolUse` hook still denies a bare `xcodebuild … test`.
**Why:** "A test run kills the running Kiteloop" was true only because the host carried the running app's bundle identifier. Measured: the full suite (6307 tests, green, postflight green) ran with the installed app open and its process was the same one before and after.
**Evidence:** `docs/suite-status.md` row 2026-12-23T15:43:46Z; `scripts/test-run-unit-suite.sh` ("--beside-app").
**Status:** holds

## [2026-12-24] A notice is its own record, and an alarm is acknowledged by the person only
**Kind:** choice made
**What:** Everything the person is told away from the Mac — a routine's firing, and what a script says through `POST /v1/notify` — is a `Notice` kept in `~/.kiteloop/notices.jsonl`, with an urgency (`normal`, `time-sensitive`, `alarm`). Reminders hang off the notice, not the routine run, so a script's alarm and a routine's alarm repeat by the same rule. `POST /v1/notices/{id}/acknowledge` is a human gate.
**Why:** A monitor that already knows what to say should not need, pay for, or depend on an agent's turn; and an alarm that an agent could acknowledge is an alarm an agent could silence. How often and how many times an alarm repeats is the caller's (`remind`), not a constant in the app.
**Evidence:** `NoticeCenter`, `NoticeRoute.answersForThePerson`, `ControlAccessTests`.
**Status:** holds

## [2026-12-24] "Only when changed" compares the check's output with the last turn that started on it
**Kind:** choice made
**What:** A `whenChanged` routine keeps a digest of what its check printed on the run a turn started for (`RoutineRun.checked`) and skips an occurrence whose check prints the same. A turn that said nothing clears the digest.
**Why:** A check that lists open pull requests prints the same list all day; skipping on an empty output alone sent a turn every interval. Comparing with the last *started* turn, and forgetting a failed one, means nothing is skipped that the person was never told.
**Evidence:** `RoutineRunner.Check.onlyIfChanged`, `RoutineRunnerChangeTests`.
**Status:** holds

## [2026-12-24] The watch sends through the phone first
**Kind:** choice made
**What:** A message from the watch app leaves by the first route that works: relayed by the phone while WatchConnectivity says it is reachable, then posted straight to the Mac's address, then queued (`transferUserInfo`) for the phone.
**Why:** The phone holds every route to the Mac the person set up, a tailnet included, and a watch has no tailnet of its own; the direct post covers a watch on the Mac's own network. A watch away from both the phone and that network has no route, so the message waits rather than fails.
**Evidence:** `WatchRoute.order`, `WatchLinkTests`.
**Status:** holds

## [2026-12-24] A project opens to its Overview, not to a chat
**Kind:** choice made
**What:** `ProjectSession.bootstrap` selects `ProjectSession.overviewScreenID`; the Overview is the first row of the sidebar. It is a reading (`ProjectOverview`) of what the routines, the notices, the waiting list and the backlog already hold, with no store of its own, and a section the project has nothing for is left out. Its "Latest" is the newest notice per routine or source, so its length follows what the project has and not a number picked here.
**Why:** The app is used as standing agents per project — on a schedule, on an event, on call — and a chat as the front door showed none of that. An agent with no routine is listed as on call so the page names the whole team.
**Evidence:** `ProjectOverviewTests`, `ProjectOverviewViewTests`.
**Status:** holds


## [2026-12-24] A to-do is the person's own item, not a backlog item
**Kind:** decision
**What:** What only the person can do is a `Todo`, kept in the project's `.kiteloop/todos.md`, with no status, branch or run. Agents and other apps add one over `POST /v1/todos`; there is no built-in agent tool for it. A sensor or a service is never the app's business: a script or an agent reads it and raises a notice or adds a to-do.
**Why:** A backlog item is work for an agent, with a definition of ready and a merge gate; "order paint" has none of that and would be refused at pickup. Every item answers "who does it, and when" — a script now (notice), an agent on a schedule (routine), an agent when queued (backlog), the person (to-do) — and a fifth list would have been a second backlog.
**Evidence:** `TodoTests`, `KiteloopControlServerTodosTests`.
**Status:** holds

## [2026-12-24] One waiting list
**Kind:** rule
**What:** Whatever waits on the person is a row of `WaitingOnYou` — an unacknowledged alarm and a due to-do beside approvals and questions — so the drawer, the menu bar, `GET /v1/attention`, the Overview and the phone's Waiting tab draw the same rows. A new thing that waits is a new `Gate`, not a new list.
**Why:** Alarms first shipped on the Overview and the phone's Inbox only, a second waiting list beside the first; to-dos would have made a third.
**Evidence:** `WaitingOnYouTests.testAlarmsAndDueToDosAreRowsOfTheSameListAndCountedApart`, `AttentionReportTests`.
**Status:** holds

## [2026-12-24] One way of writing when
**Kind:** decision
**What:** A to-do that repeats is read through `RoutineSchedule`, the routine's own schedule, and the morning's push of due to-dos goes out at the digest's time already in Settings. Days of the month (`monthly`, `last` included) were added to that one schedule and serve both.
**Why:** A second recurrence grammar for to-dos, or a second time-of-day setting, would drift from the routines'. An urgent to-do's push is time-sensitive and not an alarm: the to-do itself is what waits, so an alarm would wait twice.
**Evidence:** `MonthlyScheduleTests`, `TodoTests`.
**Status:** holds

## [2026-12-25] Every agent knows where it runs and can act on it
**Kind:** decision
**What:** Operator tools are on for an agent, a template or a package that says nothing of them (`AgentControlAccess.enabledWhenUnstated`), and every agent's system prompt opens with `OperatorToolsKnowledge.orientation` — that it runs in Kiteloop, what the app's routine, to-do, notice and backlog item are, and not to use its session's own timers for them — whatever credential it holds. Off is still a person's choice per agent, and such an agent is told it holds none. What an agent may not do is unchanged: the human gates answer 403 and a configuration change, a routine included, waits on the person's approval. The setup wizard's ticks are unchanged — a package that states Operator tools on is still listed unticked — and a pack's install plan still names the credential each of its agents would hold.
**Why:** An agent asked for "a reminder" in chat did not know it ran in Kiteloop: it tried Apple Reminders, then set a timer in its own session that nothing in the app shows, then read the app's source to find the control API it had no token for. The knowledge travelled only with the grant, and the grant was off unless asked for.
**Evidence:** `OperatorToolsOrientationTests`, `KiteloopControlServerHireAgentTests.testAnAgentWithOperatorToolsOffIsStillToldWhereItRuns`.
**Status:** holds

## [2026-12-25] The phone's one-tap replies come from the conversation
**Kind:** decision
**What:** The phone offers, in order, the reply the agent's own Claude session predicts comes next, then Yes and No when the agent's last message ends in a question, then whatever the person wrote under Quick replies. The built-in list is empty. A session a person talks to is started with `--prompt-suggestions`, when the installed CLI's own `--help` lists that flag (a CLI given one it does not know refuses to start), and its `prompt_suggestion` line is read off stdout apart from any turn; an unattended run is not asked for one. The suggestion is dropped when the next turn begins or the session changes.
**Why:** The three built-in replies ("Continue", "Yes, go ahead", "Run the tests") were written for a coding agent and sat under every chat, including one that reports a room's humidity. A reply worth a tap depends on what was just said, and the session already predicts it.
**Evidence:** `PromptSuggestionTests`, `AgentChatStreamTests.testTheStateGoesOutAgainWithTheSuggestedReplyAndAgainWhenItPasses`; a two-turn trial against Claude Code 2.1.358 returned "Yes, move it to 70%" after the second turn and nothing after the first.
**Status:** holds

## [2026-12-26] A routine can speak without its agent, and keep quiet after it has
**Kind:** decision
**What:** A routine with a check may send what the check printed as the message itself (`send: check`): no turn starts, nothing is spent and no budget has a say. What was sent stands in the agent's chat and is given to the agent under the next message anyone sends it. Separately, `quietFor` skips a routine's scheduled and triggered firings for that many minutes after one that said something; Run now is not held. Neither has a default: a routine says both or has neither.
**Why:** Two days of use: a one-sentence alert cost a full agent turn each time, and a reading that hovered around its limit produced three messages for one condition. The check already knew what to say, and the fix for the repeats had to be written into one project's own script, where the next monitor would not find it.
**Evidence:** `RoutineRunnerDirectTests`, `RoutineDirectTests`; the routines' ledger for the two days before, where each alert of one routine cost about half a dollar in token-equivalents.
**Status:** holds

## [2026-12-30] A routine that sends only what changed compares its check line by line
**Kind:** decision
**What:** `whenChanged` speaks when the check prints a line it did not print last time. Output that only lost lines is skipped, and what is left becomes the new thing to compare with, so a line that comes back is told again. A run recorded before lines were kept is compared as a whole, as before.
**Why:** A check that lists several things to do printed A, then A and B, then A again, and the third firing sent A a second time: the whole text had changed, though nothing in it was news. Whether a text differs is not the question the person cares about; whether it says something they have not been told is.
**Evidence:** One routine's ledger over a day, where the same line reached the phone at 00:40 and again at 02:40 with a second line appearing and clearing in between; `NoticeTests.testACheckThatOnlyLostLinesHasNothingNew`, `RoutineRunnerChangeTests.testACheckThatOnlyLostALineSendsNothingAndTheLineIsNewWhenItComesBack`.
**Status:** holds

## [2026-12-30] The suite's copy of the app hands over to the real one when a person opens it
**Kind:** decision
**What:** The host `run-unit-suite.sh --beside-app` builds (`ai.kasatkin.kiteloop.tests`) checks at launch whether a test is running it. If none is, it opens the real app, the installed copy before a build folder's, and exits.
**Why:** The copy has the app's name and icon and its own settings, so opened from Spotlight or a recent-items list it looks like Kiteloop with every project gone. Renaming the product would move the test host's path; the copy knowing what it is costs one check at launch.
**Evidence:** A person opened the copy by hand and found one project where six were open; `TestHostCopyTests`.
**Status:** holds

## [2026-12-30] The run history's count is each routine's own
**Kind:** finding
**What:** The routines' run history read back the newest 500 runs across every routine. It now reads back each routine's newest 500. What a routine owes at launch is worked out from its last run on record, so a routine with none owes its last occurrence again.
**Why:** Two checks running every five and ten minutes recorded more than 500 runs a day between them. A restart then found no run on record for anything that had last run more than a day before, and sent a week's worth of scheduled messages at once.
**Evidence:** 515 runs in the 24 hours before a restart that fired five routines at the same second, three of them not due for days; `RoutineStoreTests.testAFrequentRoutineDoesNotPushAnothersLastRunOut`.
**Status:** holds

## [2026-12-31] The routines' ledger and the notices are written off the main thread
**Kind:** decision
**What:** `RoutineStore.append` and `NoticeLog.append` hand the line to one serial queue per file; a read of either file waits for that queue first, and the app waits for both before it quits. The append itself still waits for the drive.
**Why:** The runner and the notice centre call from the main thread, and an append that waits for the drive holds it for as long as the drive takes. A check that runs every few minutes writes a line each time, said or not.
**Evidence:** Main-thread hitch warnings in three days of logs with nothing else running; `RoutineStore.flush`, `NoticeLog.flush`.
**Status:** holds

## [2026-12-31] A queued prompt's reply is written down, and not sent again
**Kind:** decision
**What:** A routine's prompt that waited behind a busy agent has its run closed when that turn ends, with the reply or as failed. No second notice goes out for it.
**Why:** The person was told it queued and that the reply comes in the chat, and the chat's own end-of-turn push says when. A run left `queued` reads as one still waiting, and a routine that sends only what changed never recorded what that turn told.
**Evidence:** `RoutineRunnerTests.testAPromptThatWaitedInTheQueueHasItsReplyWrittenDownWhenItsTurnEnds`.
**Status:** holds

## [2026-12-31] One router says which page the phone shows
**Kind:** decision
**What:** `AppRouter` holds the tab, Home's stack and what is open over a project's page. A destination is a whole address, and going to one rebuilds the stack as Home, the project, the page. The chat is a page on that stack with a model of its own, registered at the stack's root. Sheets close when the router moves; a form with unsaved changes holds the destination and asks.
**Why:** Home and the project's page each followed a tapped notification in their own way, so a chat could be swapped in place, an approval's review could sit beside a chat, and a sheet stayed over the page the tap asked for. Which screen won depended on the order two views reacted in.
**Evidence:** `AppRouterTests`; a cold start in the simulator straight into an agent's chat lands on the chat with Back to its project.
**Status:** holds

## [2027-01-01] A project's numbers are readings in a file, and Kiteloop does not know where they come from
**Kind:** decision
**What:** What a project measures itself by is kept as one JSON line a reading in `.kiteloop/numbers.jsonl`, with a label, a goal and a floor in `.kiteloop/numbers.json`. A routine's check appends a line, or another app calls `POST /v1/numbers`; Kiteloop shows the newest reading, its move over the week and a line of the past days, and tells the person once when a number crosses its goal or its floor. A routine gets no field for it.
**Why:** Every project counts something different, and fetching each one needs its own credentials and judgement, which is the project's agents' to set up. A file a script can append to with no credential keeps the app to storing and showing, as with a sensor a routine's check reads.
**Evidence:** `ProjectNumbersTests`, `KiteloopControlServerTodosTests.testAReadingIsWrittenDownListedShownOnTheOverviewAndItsGoalSaidOnce`.
**Status:** holds
