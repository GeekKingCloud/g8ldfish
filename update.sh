#!/usr/bin/env bash
# update.sh — Update a local g8ldfish install
#
# Usage:
#   g8ldfish update [options]
#
# Aliases: migrate, patch
#
# Options:
#   --walk       — Search parent directories for a project .g8ldfish/ folder
#   --help|-h   — Show update usage help and exit

# ── Setup ─────────────────────────────────────────────────────────────────────
set -euo pipefail

ORCHESTRATOR_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INSTALL_DIR="$HOME/g8ldfish"
BIN_DIR="$HOME/.local/bin"
INSTALLER_URL="https://raw.githubusercontent.com/GeekKingCloud/g8ldfish/main/install.sh"
# shellcheck source=funcs/helpers.sh
source "$ORCHESTRATOR_DIR/funcs/helpers.sh"

is_package_install() {
  [[ -f "$ORCHESTRATOR_DIR/package.json" && ! -d "$ORCHESTRATOR_DIR/.git" ]]
}

shell_quote() {
  local value="${1//\'/\'\\\'\'}"
  printf "'%s'" "$value"
}

cmd_escape_path() {
  local value="${1//%/%%}"
  printf '%s' "$value"
}

write_windows_cmd_wrapper() {
  local command_name="$1"
  local target_script="$2"
  local bash_path=''
  local target_path=''
  local git_root=''
  local git_bash_path=''
  local git_bash_unix=''

  if ! command -v cygpath > /dev/null 2>&1; then
    return 0
  fi

  git_root="$(cygpath -w /)"
  git_bash_path="${git_root}\\bin\\bash.exe"
  git_bash_unix="$(cygpath -u "$git_bash_path" 2>/dev/null || true)"
  if [[ -n "$git_bash_unix" && -x "$git_bash_unix" ]]; then
    bash_path="$git_bash_path"
  else
    bash_path="$(cygpath -w "$(command -v bash)")"
  fi
  target_path="$(cygpath -w "$target_script")"
  bash_path="$(cmd_escape_path "$bash_path")"
  target_path="$(cmd_escape_path "$target_path")"
  printf '@echo off\r\nsetlocal\r\n"%s" "%s" %%*\r\n' "$bash_path" "$target_path" > "$BIN_DIR/$command_name.cmd"
}

refresh_bin_wrappers() {
  local target_script="$INSTALL_DIR/g8ldfish.sh" _bin

  [[ -f "$target_script" ]] || return 0
  mkdir -p "$BIN_DIR"
  chmod +x "$target_script"
  for _bin in g8ldfish goldfish gf g8; do
    printf '#!/usr/bin/env bash\nexec %s "$@"\n' "$(shell_quote "$target_script")" > "$BIN_DIR/$_bin"
    chmod +x "$BIN_DIR/$_bin"
    write_windows_cmd_wrapper "$_bin" "$target_script"
  done
}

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
    [[ -d "$dir/.g8ldfish" ]] && printf '%s\n' "$dir"
    return 0
  fi
  while [[ "$dir" != "/" && -n "$dir" ]]; do
    if [[ -d "$dir/.g8ldfish" ]]; then
      printf '%s\n' "$dir"
      return 0
    fi
    dir="$(cd "$dir/.." && pwd)"
  done
}

printf '\n'
printf '+--------------------------------------------------+\n'
printf '|               g8ldfish — update                      |\n'
printf '+--------------------------------------------------+\n'
printf '\n'

# ── Update or reinstall ───────────────────────────────────────────────────────
# CLI updates are intentionally explicit: non-git installs are not silently
# replaced by a remote shell script.
printf '  Phase 1: CLI update\n\n'

if is_package_install; then
  printf '  [WARN] Automatic CLI update is not available for this install.\n' >&2
  printf '         This looks like a package-manager install.\n' >&2
  printf '         Update with one of:\n' >&2
  printf '           bun update -g g8ldfish\n' >&2
  printf '           npm update -g g8ldfish\n' >&2
  printf '         Project files will still be synced below.\n\n' >&2
elif [[ -d "$INSTALL_DIR/.git" ]]; then
  before=''
  after=''
  before=$(git -C "$INSTALL_DIR" rev-parse HEAD)
  printf '  Pulling latest from remote...\n'
  git -C "$INSTALL_DIR" pull --ff-only
  after=$(git -C "$INSTALL_DIR" rev-parse HEAD)
  if [[ "$before" == "$after" ]]; then
    printf '\n  [OK] g8ldfish CLI already up to date.\n'
  else
    printf '\n  [OK] g8ldfish CLI updated. Changes:\n\n'
    git -C "$INSTALL_DIR" log --oneline "${before}..${after}" | sed 's/^/    /'
  fi
  refresh_bin_wrappers
else
  printf '  [WARN] Automatic CLI update is not available for this install.\n' >&2
  printf '         g8ldfish could not update the existing install at %s,\n' "$INSTALL_DIR" >&2
  printf '         because it is not a git checkout.\n' >&2
  printf '         Reinstall manually with:\n' >&2
  printf '         curl -fsSL %s | bash\n\n' "$INSTALLER_URL" >&2
fi

printf '\n  Phase 2: Project sync\n\n'
project_root="$(resolve_update_project_root)"
if [[ -z "$project_root" ]]; then
  printf '  [SKIP] Not inside a g8ldfish project (no .g8ldfish/ found).\n'
  printf '         Run "g8ldfish init" in a project directory to set one up.\n\n'
  exit 0
fi

printf '  Project: %s\n\n' "$project_root"
_setup "$project_root"
_ensure_config
printf '  [OK]  .g8ldfish/\n'
printf '  [OK]  .g8ldfish/config.env\n'
printf '\n  Done.\n\n'
