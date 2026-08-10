#!/usr/bin/env bash
# uninstall.sh — Remove a local g8ldfish install
#
# Usage:
#   g8ldfish uninstall
#
# Aliases: flush, purge
#
# ── Setup ─────────────────────────────────────────────────────────────────────
set -euo pipefail

INSTALL_DIR="$HOME/g8ldfish"
BIN_DIR="$HOME/.local/bin"

show_help() {
  awk 'NR==1{next} /^# ── /{exit} /^#/{sub(/^# ?/,""); print; next} /^[^#]/{exit}' "$0"
}

safe_arg() {
  printf '%s' "$1" |
    LC_ALL=C sed -E $'s/\x1B\\][^\x07\x1B]*(\x07|\x1B\\\\)//g; s/\x1B[P_^X][^\x1B]*(\x1B\\\\)//g; s/\x1B\\[[0-?]*[ -/]*[@-~]//g; s/\x1B\\].*//g; s/\x1B[P_^X].*//g; s/\x1B[@-Z\\\\-_]//g; s/\x1B//g' |
    LC_ALL=C tr '\n\t' '  ' |
    LC_ALL=C tr -d '\000-\010\013\014\015-\037\177'
}

# ── Parse flags ───────────────────────────────────────────────────────────────
while [[ $# -gt 0 ]]; do
  case "$1" in
    --help|-h)
      show_help
      exit 0
      ;;
    -*)
      printf 'Error: unknown option "%s".\n' "$(safe_arg "$1")" >&2
      exit 1
      ;;
    *)
      printf 'Error: unexpected argument "%s".\n' "$(safe_arg "$1")" >&2
      exit 1
      ;;
  esac
done

# ── Confirmation ──────────────────────────────────────────────────────────────
confirmation_response() {
  local prompt="$1"
  local response="${G8LDFISH_UNINSTALL_CONFIRM_RESPONSE:-}"

  if [[ -n "$response" ]]; then
    printf '%s\n' "$response"
    return 0
  fi

  if read -r -p "$prompt" response </dev/tty 2>/dev/null; then
    printf '%s\n' "$response"
  else
    printf 'n\n'
  fi
}

printf '\n'
printf '+--------------------------------------------------+\n'
printf '|               g8ldfish — uninstall                   |\n'
printf '+--------------------------------------------------+\n'
printf '\n'

# ── Remove launchers ──────────────────────────────────────────────────────────
for _bin in g8ldfish goldfish gf g8; do
  if [[ -e "$BIN_DIR/$_bin" ]]; then
    rm "$BIN_DIR/$_bin"
    printf '  [REMOVED]  %s/%s\n' "$BIN_DIR" "$_bin"
  else
    printf '  [SKIPPED]  %s/%s (not found)\n' "$BIN_DIR" "$_bin"
  fi
  if [[ -e "$BIN_DIR/$_bin.cmd" ]]; then
    rm "$BIN_DIR/$_bin.cmd"
    printf '  [REMOVED]  %s/%s.cmd\n' "$BIN_DIR" "$_bin"
  else
    printf '  [SKIPPED]  %s/%s.cmd (not found)\n' "$BIN_DIR" "$_bin"
  fi
done

# ── Remove install tree ───────────────────────────────────────────────────────
# Project .g8ldfish folders are runtime data for user projects and are deliberately
# left untouched by uninstall.
confirm="$(confirmation_response "Remove g8ldfish install at $INSTALL_DIR? [y/N]: ")"
case "${confirm:-n}" in
  y|Y|yes|YES)
    rm -rf -- "$INSTALL_DIR"
    printf '  [REMOVED]  %s\n' "$INSTALL_DIR"
    ;;
  *)
    printf '  [KEPT]     %s\n' "$INSTALL_DIR"
    ;;
esac

printf '\n  g8ldfish uninstalled.\n'
printf '  Your project .g8ldfish/ folders are untouched.\n\n'
