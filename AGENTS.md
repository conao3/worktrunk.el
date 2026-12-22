# AGENTS.md

`worktrunk.el` is an Emacs Lisp integration for the `wt` command-line tool from [worktrunk](https://github.com/max-sixty/worktrunk).

## Layout

- `worktrunk.el`: main package implementing synchronous JSON queries (`wt list --format=json`), `diff-mode` viewing (`wt step diff`), interactive terminal execution (`shell`, `term`, `vterm`, `eat`), and `worktrunk-list-mode`.
- `test/worktrunk-tests.el`: unit and integration tests written with `cort` (does not `provide` a feature).
- `Keg`: package recipe and development dependencies (`cort`) for `keg`.
- `Makefile`: `build`, `lint`, `test`, `version-check`, `check`, and `clean` targets.
- `flake.nix`: Nix development shell (`emacs31`, `git`, `gnumake`, `jq`, `keg`, `elsmith`), `packages.default` (`nix build` / `nix run`), and `alejandra` formatting (`nix fmt`).
- `.github/workflows/test.yml`: runs `make lint test` across the Emacs version matrix (`26.1` through `31.1` plus `snapshot`) and runs `make version-check` and `nix build` with Nix.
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
- `make version-check`: inspect `.el` sources with `elsmith` and `jq` to ensure no functions, macros, or variables require an Emacs version newer than `Package-Requires` (`26.1`).
- `make check`: run `build`, `lint`, `test`, and `version-check`.

## Conventions

- Write all code, comments, docstrings, error messages, and documentation in English.
- Prefix public symbols with `worktrunk-` and internal symbols with `worktrunk--`.
- Read-only `wt` queries run synchronously with `call-process` and sanitized environment variables; interactive mutating `wt` subcommands run in a terminal buffer with `WORKTRUNK_DIRECTIVE_CD_FILE` tracking.
- Keep `Package-Requires` minimum Emacs version (`26.1`) included in the CI matrix.
- Whenever `.github/workflows/*.yml` changes, regenerate and verify `.github/workflows/actions.lock` with `gh actions-lock --no-interactive` and `gh actions-lock --verify`.
