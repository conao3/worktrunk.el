# CI execution-time audit

One win. Step times come from the GitHub Actions API; queue wait is excluded.

## CI-01: the `nix` job recompiles `elsmith` on every run

- Location: `.github/workflows/test.yml`, `nix` job. No Nix store cache is configured.
- `nix develop --command make version-check` took 94, 95, 114 and 92 s in the four latest runs (51915980261, 51887561530, 51711739319, 51689658871). It is the longest step in the workflow.
- In run 51915980261 the log shows the `elsmith-0.2.0` build starting at 07:32:55.97 and the next Nix step at 07:34:16.00, so the Rust build took about 80 s.
- Proposal: restore the built `elsmith` output from a cache keyed on `flake.lock`, using a pinned action, and regenerate `actions.lock`. The closure of `elsmith` is 57 MB.
- Expected saving: up to about 80 s per run on a cache hit, less the restore time. The restore was not measured.

## Not counted as wins

- `build`, `e2e` and `nix` have no `timeout-minutes`, and the workflow has no `concurrency` group. These limit hung or superseded runs but save nothing in a normal run.
- `purcell/setup-emacs` takes 9 to 20 s per job; no redundant call was found.
- `make lint test` takes 5 to 7 s, `make test-e2e` 3 to 6 s, `nix build` 3 to 4 s and `nix flake check` 4 s.
- No `--max-jobs 1` is used.
