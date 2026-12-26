# Independent disproof

Base: `813fd1be81b4eeeb251c2af20592458a73bff30d`. Stage 1: `c77b8421f22fc016b77d0643923ba6f9001dc460`.

Survived: 8 / Disproved: 2 / Vetoed: 0

Emacs 31.1 and wt 0.84.0 from the repository's nix develop shell, in a scratch copy of the base. The unit baseline passed 55 of 55. No source or test file was changed.

## SLOP-01: survived

- Location: `worktrunk.el:354` (bug)
- Evidence: Reproduced with real wt 0.84.0: merge from the root exits 0, the directory exists at process exit and is gone 3 s later, 0 prompts, both visiting buffers stay live. README.org promises the prompt for merged worktrees.
- Fix constraints: Use a bounded, timer-based recheck that never blocks Emacs and never prompts if the directory survives. The e2e test must wait on the condition, not a fixed sleep.

## SLOP-02: survived

- Location: `worktrunk.el:727` (bug)
- Evidence: Reproduced with real wt: merge from sub/ gives 1 prompt, closes sub/a.txt and leaves the root note.txt buffer live. An isolated check, with the directory deleted before matching, shows the recorded path is not the root and misses the root buffer, so this is independent of SLOP-01.
- Fix constraints: worktrunk-list-merge already passes the row's worktree path; keep that binding taking precedence.

## SLOP-03: survived

- Location: `worktrunk.el:304` (bug)
- Evidence: Reproduced with real wt remove: the symlink-visiting buffer matches before removal, then gets 0 prompts and stays live. The plain-path control gets 1 prompt and is closed.
- Fix constraints: Capture the match information before removal. Do not kill buffers without the existing prompt.

## SLOP-04: disproved

- Location: `worktrunk.el:1145` (bug)
- Evidence: The stale row reproduces, but it is documented behavior: README.org:106 says 'Refresh after the terminal command finishes.' Pressing g drops the row, and worktrunk-cleanup-remove refreshes and rechecks the row after confirmation, before any wt remove, so a stale Ready row cannot start a removal. Automatic refresh is a feature request.

## SLOP-05: survived

- Location: `worktrunk.el:1035` (bug)
- Evidence: Reproduced with a nested git init: the same buffer object is reused, its rows show only the nested repository, and its origin is overwritten. In the reverse order the outer repository gets its own buffer, so the behavior depends on opening order.
- Fix constraints: Keep buffer reuse for subdirectories and linked worktrees of the same repository, which existing tests cover.

## SLOP-06: survived

- Location: `test/worktrunk-tests.el:100` (vacuous-test)
- Evidence: Mutation check: with each handler unbound in turn, tests other than this one also fail. term: terminal-switch-2 and fast-terminal-exit-3. vterm and eat: vterm-and-eat-backends. shell: 12 errored cases. The deftest adds no detection. No suite speedup is claimed.
- Fix constraints: Delete only this deftest (55 to 51 cases).

## SLOP-07: survived

- Location: `worktrunk.el:632` (dead-code)
- Evidence: A repository-wide search finds only the definition and two test callers (unit line 213, e2e line 133). The symbol is internal (double dash), has no autoload and is absent from the public API surface. External use of the private symbol was not searched.
- Fix constraints: Map car over worktrunk--branch-candidates in both tests and keep their assertions, including the --minimal log check.

## CI-01: survived

- Location: `test.yml, nix job` (ci)
- Evidence: The Actions API confirms the version-check step took 94, 95, 114 and 92 s in the four cited runs. Here, the elsmith closure is 54.6 MiB, 17 MB as a zstd binary cache, and restored from local disk into an empty store in 0.3 s. GitHub cache transfer time was not measured, but would have to exceed about 80 s to cancel the saving.
- Fix constraints: Pin the action, regenerate and verify actions.lock, and key on flake.lock. Measure a cache-hit run before claiming a figure.

## TENWH-01: survived

- Location: `worktrunk.el:1121` (performance)
- Evidence: Independent prototype with at most 4 concurrent git processes and one truename per buffer. 12 pairs with alternating order, output equal including text properties in 12 of 12. 8 linked worktrees, 300 refs: 137.4 to 75.9 ms, 1.863x, 95% CI 1.790 to 1.938. 24 linked worktrees, 3000 refs: 349.5 to 153.4 ms, 2.269x, 95% CI 2.223 to 2.316. Smaller than Stage 1 reported, but both lower bounds clear 1.5x.
- Fix constraints: Cap concurrency, keep nil for an unknown count, and preserve remote, quoted and NUL path filtering plus symlink matching. The benchmark did not cover those edge cases.

## TENWH-02: disproved

- Location: `worktrunk--branch-candidates` (performance)
- Evidence: Rejected on Stage 1's own figures: the 95% lower bounds are 1.008x and 1.305x, below 1.5x. Stage 1 already marked it NOOP. Not re-benchmarked.

## Victim-Sleep Veto Rule

No finding proposes removing a victim sleep, so nothing is vetoed. The kept sleeps at test/worktrunk-tests.el lines 518, 546, 636, 682 and 902 must stay.
