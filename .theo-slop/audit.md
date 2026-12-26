# Slop audit

Base: `813fd1be81b4eeeb251c2af20592458a73bff30d`. Seven findings. SLOP-01 to SLOP-05 were each reproduced once with the real `wt` 0.84.0 on Emacs 31.1; SLOP-06 and SLOP-07 come from static reading.

## SLOP-01 (high, bug): The close-buffers prompt is skipped when the worktree directory still exists at process exit, which is the usual case for wt merge.

- Location: `worktrunk.el:354`
- Cause: wt merge removes the worktree in the background, so the directory still exists when the terminal process exits. worktrunk--schedule-post-finish checks once at run-at-time 0, and worktrunk--prompt-close-removed-buffers returns silently because the directory is still there. README.org:39 documents this prompt for merged worktrees.
- Evidence: Real wt 0.84.0, merge from the worktree root: exit 0, directory present at process exit, absent 2 s later, 0 prompts, both visiting buffers still live. wt printed "Removing feat worktree & branch in background".
- Suggested fix: Poll for a bounded time until the directory disappears, then prompt. Do not prompt if it survives. Add an e2e test that runs a real merge.

## SLOP-02 (medium, bug): worktrunk-merge records the current directory, not the worktree root, as the path to be removed.

- Location: `worktrunk.el:727`
- Cause: default-directory is a subdirectory for any file below the root, so only buffers under that subdirectory are matched.
- Evidence: Real wt, merge started in <worktree>/sub: 1 prompt, the sub/a.txt buffer was closed, the root note.txt buffer stayed live after the worktree was gone.
- Suggested fix: Resolve the worktree root before merging (for example the current item of wt list --minimal, or git rev-parse --show-toplevel).

## SLOP-03 (medium, bug): Buffers opened through a symlink to the worktree are missed after removal.

- Location: `worktrunk.el:304`
- Cause: worktrunk--buffers-in-directory runs after the directory is deleted. file-in-directory-p is then unreachable and only the literal prefix test remains.
- Evidence: Real wt remove, buffer visiting <link>/note.txt: matched by worktrunk--buffers-in-directory before removal, still live after it. Control through the plain path: buffer closed.
- Suggested fix: Collect the matching buffers, or their true names, before starting the removal.

## SLOP-04 (low, bug): The cleanup preview is not refreshed after a successful removal.

- Location: `worktrunk.el:1145`
- Cause: worktrunk-cleanup-remove does not bind worktrunk--origin-list-buffer, and worktrunk--schedule-post-finish only knows worktrunk-list-refresh.
- Evidence: Real wt: removal exit 0, directory gone, preview still lists the row as "Ready".
- Suggested fix: Record the preview as the origin buffer and refresh it through revert-buffer-function.

## SLOP-05 (low, bug): Opening a list inside a nested repository takes over the outer repository list buffer.

- Location: `worktrunk.el:1035`
- Cause: worktrunk-list--matches-directory-p uses path containment, so a submodule or nested clone matches the outer list before wt is asked which repository it belongs to.
- Evidence: git init in <repo>/nested, then worktrunk-list there: same buffer object, rows replaced by the nested repository only.
- Suggested fix: Compare the reported main worktree path after wt list rather than containment alone.

## SLOP-06 (low, vacuous-test): worktrunk/known-backend-handlers only asserts fboundp for four private functions (4 of 55 unit cases).

- Location: `test/worktrunk-tests.el:100`
- Cause: worktrunk/terminal-switch and worktrunk/vterm-and-eat-backends call all four handlers and would fail if any were missing.
- Evidence: Static reading of both suites. No deletion was performed in Stage 1.
- Suggested fix: Delete the deftest; the unit count goes from 55 to 51.

## SLOP-07 (low, dead-code): worktrunk--branch-names has no caller in worktrunk.el.

- Location: `worktrunk.el:632`
- Cause: worktrunk--read-branch calls worktrunk--branch-candidates directly, so only the tests use this wrapper.
- Evidence: A search for every definition name found no other reference in worktrunk.el; the callers are in test/worktrunk-tests.el and test/worktrunk-e2e-tests.el.
- Suggested fix: Remove the wrapper and map car over worktrunk--branch-candidates in the tests.

## Reviewed and kept

- `test/worktrunk-tests.el:636`: Victim process: exec sleep 10 is killed when shell-mode-hook signals.
- `test/worktrunk-tests.el:902`: Victim process: exec sleep 20 is killed with its terminal buffer.
- `test/worktrunk-tests.el:682`: sleep 0.1 keeps wt alive until the test selects another window; needed for ordering.
- `test/worktrunk-tests.el:518 and :546`: sleep 0.05 makes the fake backends exit after the package installs its sentinel; needed for the async path.
- `test/worktrunk-tests.el:601`: Overlaps the first terminal-edge-cases test but uses the public comint hook; kept.

## Baseline

Ten repetitions per suite, no failures or flakes.

| Suite | Tests | Median | Min | Max |
|---|---|---|---|---|
| unit | 55 | 1388 ms | 1323 ms | 1458 ms |
| e2e_ert | 4 | 1443 ms | 1343 ms | 1579 ms |
| e2e_cort | 6 | 1898 ms | 1818 ms | 1999 ms |
