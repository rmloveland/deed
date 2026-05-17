# AGENTS.md — Guidance for AI Agents Working on Deed

## Project Overview

Deed is a terminal directory editor written in Perl. It is a single-file
application (`deed.pl`) with a companion test file (`deed.t`). Inspired by
Emacs `dired`, `vifm`, and `ranger`, it provides vi-style keybindings for
browsing and manipulating directory contents in a terminal.

## Repository Layout

```
deed.pl          — the entire application (~1500 lines)
deed.t           — test suite (~1350 lines, uses Test::More)
Makefile         — build/install/test targets
README.pod       — user-facing documentation (generated via podselect from deed.pl)
.githooks/       — pre-commit hook that runs the test suite
.gitignore       — ignores editor backups and perltidy artifacts
```

## Architecture

`deed.pl` is organized into internal packages (all in one file):

| Package         | Responsibility                              |
|-----------------|---------------------------------------------|
| `Deed::Util`    | Pure-function helpers (clamping, paths, quoting) |
| `Deed::Entry`   | Data type for a single directory entry      |
| `Deed::FS`      | Filesystem operations (listing, copy, rename, delete, mkdir) |
| `Deed::Model`   | Application state (cursor, marks, flags, jump list) |
| `Deed::View`    | Terminal rendering (ANSI escape sequences)   |
| `Deed::Input`   | Keyboard input, prompts, tab completion      |
| `Deed::App`     | Main event loop, key dispatch                |
| `Deed::CLI`     | Argument parsing, entry point                |
| `main`          | Calls `Deed::CLI::run`                       |

## Languages & Dependencies

- **Perl 5** (strict, warnings, utf8). No non-core CPAN modules are required
  at runtime.
- Tests use `Test::More`, `File::Temp`, `FindBin`, and other core modules.
- The terminal interface uses `Term::ReadKey` (commonly available but
  technically non-core on some systems).

## Building & Testing

```sh
make test       # runs: prove -lv deed.t
make tidy       # runs perltidy on deed.pl and deed.t
make readme     # regenerates README.pod from deed.pl's POD
make install    # runs tests, builds man page, copies to ~/bin
```

The pre-commit hook (`.githooks/pre-commit`) runs `make test` automatically.
To enable it: `make hooks` (sets `core.hooksPath`).

## Key Development Rules

1. **Always run `make test` before considering a change complete.** The
   pre-commit hook enforces this, but verify manually during development.

2. **Single-file architecture.** All application code lives in `deed.pl`.
   Do not split into multiple files. New functionality goes into the
   appropriate `Deed::*` package within that file.

3. **README.pod is derived from POD in deed.pl.** Do not edit `README.pod`
   by hand in isolation; update the POD in `deed.pl` and run `make readme`,
   or edit both consistently.

4. **Tests mock `read_key`.** The test suite stubs `Deed::Input::read_key`
   (and occasionally other I/O functions) with local overrides. Follow
   the existing pattern when adding tests for interactive features.

5. **No non-core runtime dependencies.** Keep the dependency footprint
   minimal. `Term::ReadKey` is the only exception.

6. **Code style.** Use `perltidy` (`make tidy`) to format code. Follow
   the existing conventions: 4-space indent, explicit `my` declarations,
   parenthesized function calls.

## Testing Patterns

- Tests `require` the script via `require_ok($prog)` rather than importing.
- Filesystem tests use `File::Temp::tempdir(CLEANUP => 1)`.
- Interactive prompts are tested by locally redefining `Deed::Input::read_key`
  to return a scripted sequence of keystrokes.
- Output is captured by redirecting `STDOUT` to a scalar via `open`.

## Common Tasks

| Task | Command |
|------|---------|
| Run tests | `make test` |
| Format code | `make tidy` |
| Regenerate docs | `make readme` |
| Check POD validity | `make podcheck` |
| Run perlcritic | `make critique` |