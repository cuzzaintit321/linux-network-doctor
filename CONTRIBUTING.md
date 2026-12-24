# Contributing

Thank you for your interest in `linux-network-doctor`.

## Licensing note

This repository is governed by a proprietary [LICENSE](LICENSE). Public availability does not grant permission to redistribute, sell, or commercially exploit original material. Submitting a pull request indicates agreement that your contribution may be licensed under the repository's existing terms unless otherwise agreed in writing.

## Development setup

Local verification requires:

- Linux with **Bash 4.2+** and GNU coreutils `timeout`
- `python3` (used in [`tests/run.sh`](tests/run.sh) for JSON validation assertions)
- `shellcheck` (recommended locally; enforced in CI)

## Coding standards

- Preserve read-only diagnostic behavior; never modify host networking, DNS, or firewall state.
- Maintain `set -euo pipefail`, `IFS=$'\n\t'`, and **Bash 4.2+** compatibility across shell scripts.
- Keep scripts clean under `shellcheck -x -P SCRIPTDIR netcheck.sh tests/run.sh publish.sh`.
- Validate all CLI values before passing them to subprocesses and use `--` option terminators where supported.
- Never make live network requests inside [`tests/run.sh`](tests/run.sh); use deterministic command fixtures in isolated `PATH` directories.

## Verification checklist before opening a pull request

Run all local checks:

```bash
bash -n netcheck.sh tests/run.sh publish.sh
shellcheck -x -P SCRIPTDIR netcheck.sh tests/run.sh publish.sh
./netcheck.sh --help >/dev/null
./netcheck.sh --version >/dev/null
./publish.sh --help >/dev/null
bash tests/run.sh
```

Ensure all new CLI options, validation rules, and bug fixes include corresponding tests in [`tests/run.sh`](tests/run.sh) and updated documentation in [`README.md`](README.md) and [`CHANGELOG.md`](CHANGELOG.md).
