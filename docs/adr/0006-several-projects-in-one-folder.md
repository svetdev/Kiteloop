# ADR-0006: Several projects in one folder — a named project keeps its own state and works in the folder

- **Status:** Accepted — built in 0.7.4 (`ProjectFolder`)
- **Deciders:** the maintainer
- **Related:** [ADR-0001](0001-autonomous-run-model.md),
  [ADR-0005](0005-multi-repository-items.md) (companions, which this does not
  change), [`worktree-isolation.md`](../worktree-isolation.md),
  [`backlog-branch.md`](../backlog-branch.md)

## Context

A project is a folder. Its path is its identity everywhere: the tab and the
control API name it by the folder's name, every ledger row records the path,
and every piece of its state — team, backlog, autopilot settings, routines'
pin, transcripts, worktrees — lives under `<folder>/.kiteloop/`. About 440
production references read a project's path and about 60 build a
`KiteloopProject` back from one.

Some work wants two projects over the same files: a code project and an
assistant that reads and writes the same notes, or two teams with separate
backlogs in one repository. Today the second is either an agent inside the
first — sharing its backlog, autopilot, pin and spend — or impossible.

## Decision

**A named project is a project whose root is a state folder inside the
folder it works in.**

1. **Where it lives.** A project named `assistant` over `/work/notes` has its
   root at `/work/notes/.kiteloop/projects/assistant`. Its state is that
   root's own `.kiteloop/`, exactly as for any project, and its backlog is
   that root's `BACKLOG.md`. The folder's own project — the one opened from
   the folder itself — is unchanged and needs no migration.
2. **Its identity is its root.** Because the root is a real, distinct path,
   everything keyed by a project's path — ledgers, the Portfolio, recents,
   spend, the control API's `project` (the root's last component, so the
   project's name) — keeps working and keeps the two apart without change.
3. **It works in the folder.** One function, `ProjectFolder.working(_:)`, maps
   a named project's root to its folder and any other path to itself. It is
   applied where work happens rather than at every call site:
   - every child process: `SubprocessOutput`'s runner (and so every
     `SubprocessOutput.git(["-C", root, …])`), the agent CLI's working
     directory, the job launcher and the merge gate's verify;
   - the files a project reads from its folder rather than its state:
     `CLAUDE.md`, `.claude/`, `.gitignore`, the verify map, a routine's
     watched folder, and the repository walk `GroundingCheck` does.
   Only a path *equal* to a named root is mapped; a worktree or file under
   its state is a real path and is left alone.
4. **Its branches are its own.** Item branches are `kiteloop/<item>` for the
   folder's project and `kiteloop-<name>/<item>` for a named one; the backlog
   branch likewise. The sweeps that list `kiteloop/*` therefore never see
   another project's branches in the same repository.
5. **Names.** Lowercase letters, digits and dashes, not starting with a dash;
   unique within the folder because each is a directory. Named projects are
   not nested: a named project's root cannot hold named projects.
6. **What stays shared**, because it belongs to the folder, not to Kiteloop:
   Claude Code's own `CLAUDE.md`, hooks and settings under `.claude/`, the
   verify map, and the git repository itself.

## Consequences

- Two projects in one repository can each run the autopilot; they share one
  working tree, and each project's runs work in their own worktrees, so the
  folder-level "one run at a time" rule (ADR-0004) holds per project, not per
  folder.
- A missed call site that reads a named root as a folder sees an empty
  directory, not the other project's state: the failure is visible, never a
  leak.
- Closing or deleting a named project is removing its directory under
  `.kiteloop/projects/`; nothing else refers to it.

## Rejected

- **A display name only.** One project per folder with an editable label:
  small, but gives one backlog, one pin and one autopilot per folder.
- **A project id of `path#name` threaded through every service.** Every
  ledger, every `URL(fileURLWithPath: projectPath)` and every
  `KiteloopProject(rootURL:)` would need the id; a missed site would read or
  write the other project's state silently.
- **A symbolic link to the folder.** The open panel resolves links, a
  watched folder refuses them, and the state would still be shared.
