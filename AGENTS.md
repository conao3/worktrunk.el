# AGENTS.md

`worktrunk.el` is an Emacs Lisp integration for the `wt` command-line tool from [worktrunk](https://github.com/max-sixty/worktrunk).

## Layout

- `worktrunk.el`: main package implementing synchronous JSON queries (`wt list --format=json`), `diff-mode` viewing (`wt step diff`), interactive terminal execution (`shell`, `term`, `vterm`, `eat`), and `worktrunk-list-mode`.
- `test/worktrunk-tests.el`: unit and integration tests written with `cort` (does not `provide` a feature).
- `test/worktrunk-e2e-tests.el`: end-to-end tests that run the real `wt` binary from `PATH` against temporary Git repositories; loading fails when `wt` is missing.
- `Keg`: package recipe and development dependencies (`cort`) for `keg`.
- `Makefile`: `build`, `lint`, `test`, `test-e2e`, `version-check`, `check`, and `clean` targets.
- `flake.nix`: Nix development shell (`emacs31`, `git`, `gnumake`, `jq`, `worktrunk`, `keg`, `elsmith`), `packages.default` (`nix build` / `nix run`), and `alejandra` formatting (`nix fmt`).
- `.github/workflows/test.yml`: runs `make lint test` on Emacs `31.1` and `snapshot`, runs `make test-e2e` with a SHA-256 verified `wt` release binary, and runs `make version-check` and `nix build` with Nix.
- `.github/workflows/actions.lock`: pins all GitHub Actions references to immutable commit SHAs via `gh actions-lock`.
- `docs/assets/`: banner and UI screenshots captured from synthetic fixture data.

## Verification

Run the full verification suite from the Nix development shell:

```sh
nix develop -c make check
nix fmt -- --ci
nix build --no-link
nix flake check
```

Individual `Makefile` targets:

- `make build`: byte-compile `worktrunk.el` via `keg build`.
- `make lint`: run `package-lint`, byte-compile warning checks, and `checkdoc` via `keg lint`.
- `make test`: run the `cort` test suite in `test/worktrunk-tests.el`.
- `make test-e2e`: run the end-to-end suite in `test/worktrunk-e2e-tests.el` with `wt` from `PATH`.
- `make version-check`: inspect `.el` sources with `elsmith` and `jq` to ensure no functions, macros, or variables require an Emacs version newer than `Package-Requires` (`31.1`).
- `make check`: run `build`, `lint`, `test`, `test-e2e`, and `version-check`.

## Conventions

- Write all code, comments, docstrings, error messages, and documentation in English.
- Prefix public symbols with `worktrunk-` and internal symbols with `worktrunk--`.
- Read-only `wt` queries run synchronously with `call-process` and sanitized environment variables; interactive mutating `wt` subcommands run in a terminal buffer with `WORKTRUNK_DIRECTIVE_CD_FILE` tracking.
- Keep `Package-Requires` minimum Emacs version (`31.1`) included in the CI matrix.
- Distribute the package from this GitHub repository (`leaf` `:vc` or `package-vc-install`) and index it on Elispore.
- Support `wt` `0.84.0` or later (list JSON schema 2 and `wt list --minimal`). Keep the version in `README.org`, the Commentary, the unsupported-format error, and the `e2e` CI job in sync, and update the SHA-256 together with the CI version.
- Isolate `wt list` queries from the user's `[list]` configuration through `worktrunk--list-environment`.
- Whenever `.github/workflows/*.yml` changes, regenerate and verify `.github/workflows/actions.lock` with `gh actions-lock --no-interactive` and `gh actions-lock --verify`.
