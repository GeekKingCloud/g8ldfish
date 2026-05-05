#!/usr/bin/env bash
# update.sh — Update a local Goldfish install
#
# Usage:
#   goldfish update [options]
#
# Options:
#   --walk      — Search parent directories for a project .goldfish/ folder
#   --help|-h   — Show update usage help and exit

# ── Setup ─────────────────────────────────────────────────────────────────────
set -euo pipefail

ORCHESTRATOR_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INSTALL_DIR="$HOME/.goldfish"
INSTALLER_URL="https://raw.githubusercontent.com/GeekKingCloud/goldfish/main/install.sh"
# shellcheck source=funcs/helpers.sh
source "$ORCHESTRATOR_DIR/funcs/helpers.sh"

# ── Parse flags ───────────────────────────────────────────────────────────────
walk='false'

while [[ $# -gt 0 ]]; do
  case "$1" in
    --help|-h)
      _show_help "$0"
      exit 0 ;;
    --walk)
      walk='true'
      shift ;;
    *)
      if [[ "$1" == -* ]]; then
        _error "Unknown option for update: $1"
      else
        _error "unexpected argument for update: $1"
      fi
      ;;
  esac
done

# ── Project Discovery ─────────────────────────────────────────────────────────
resolve_update_project_root() {
  local dir="$PWD"
  if [[ "$walk" != 'true' ]]; then
    [[ -d "$dir/.goldfish" ]] && printf '%s\n' "$dir"
    return 0
  fi
  while [[ "$dir" != "/" && -n "$dir" ]]; do
    if [[ -d "$dir/.goldfish" ]]; then
      printf '%s\n' "$dir"
      return 0
    fi
    dir="$(cd "$dir/.." && pwd)"
  done
}

printf '\n'
printf '+--------------------------------------------------+\n'
printf '|               Goldfish — update                      |\n'
printf '+--------------------------------------------------+\n'
printf '\n'

# ── Update or reinstall ───────────────────────────────────────────────────────
# CLI updates are intentionally explicit: non-git installs are not silently
# replaced by a remote shell script.
printf '  Phase 1: CLI update\n\n'

if [[ -d "$INSTALL_DIR/.git" ]]; then
  before=''
  after=''
  before=$(git -C "$INSTALL_DIR" rev-parse HEAD)
  printf '  Pulling latest from remote...\n'
  git -C "$INSTALL_DIR" pull --ff-only
  after=$(git -C "$INSTALL_DIR" rev-parse HEAD)
  if [[ "$before" == "$after" ]]; then
    printf '\n  [OK] Goldfish CLI already up to date.\n'
  else
    printf '\n  [OK] Goldfish CLI updated. Changes:\n\n'
    git -C "$INSTALL_DIR" log --oneline "${before}..${after}" | sed 's/^/    /'
  fi
else
  printf '  [WARN] Automatic CLI update is not available for this install.\n' >&2
  printf '         Goldfish could not update the existing install at %s,\n' "$INSTALL_DIR" >&2
  printf '         because it is not a git checkout.\n' >&2
  printf '         Reinstall manually with:\n' >&2
  printf '         curl -fsSL %s | bash\n\n' "$INSTALLER_URL" >&2
fi

printf '\n  Phase 2: Project sync\n\n'
project_root="$(resolve_update_project_root)"
if [[ -z "$project_root" ]]; then
  printf '  [SKIP] Not inside a Goldfish project (no .goldfish/ found).\n'
  printf '         Run "goldfish init" in a project directory to set one up.\n\n'
  exit 0
fi

printf '  Project: %s\n\n' "$project_root"
_setup "$project_root"
_ensure_config
printf '  [OK]  .goldfish/\n'
printf '  [OK]  .goldfish/config.env\n'
printf '\n  Done.\n\n'
