#!/usr/bin/env bash
# Initial publication helper for cuzzaintit321/linux-network-doctor.
set -euo pipefail
IFS=$'\n\t'

usage() {
    printf '%s\n' \
        'Usage: publish.sh [--help]' \
        'Publishes an uninitialized local checkout to GitHub via gh CLI.'
}

while (($#)); do
    case "$1" in
        -h|--help)
            usage
            exit 0
            ;;
        *)
            printf 'Unknown option: %s\n' "$1" >&2
            usage >&2
            exit 2
            ;;
    esac
done

for cmd in git gh; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
        printf 'Missing required command: %s\n' "$cmd" >&2
        exit 2
    fi
done

script_dir=$(cd -- "$(dirname -- "$0")" && pwd)
cd -- "$script_dir" || exit 1

gh auth status
gh auth setup-git

if [[ -e .git ]]; then
    printf '%s\n' 'Git checkout already exists; inspect it before publishing manually.' >&2
    exit 1
fi

if gh repo view cuzzaintit321/linux-network-doctor >/dev/null 2>&1; then
    printf '%s\n' 'Repository already exists; inspect it before publishing manually.' >&2
    exit 1
fi

git init -b main
git add .
git -c user.name='Jason Edwards' \
    -c user.email='228125969+cuzzaintit321@users.noreply.github.com' \
    commit -m 'Add Bash network diagnostics with fixture tests and documentation'
gh repo create cuzzaintit321/linux-network-doctor --public --source . --remote origin --push \
    --description 'Read-only Linux network diagnostics utility implementing interface inspection, routing analysis, DNS troubleshooting, and optional HTTPS connectivity validation.'
