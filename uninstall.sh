#!/usr/bin/env bash
# uninstall.sh — Remove a local g8ldfish install
#
# Usage:
#   g8ldfish uninstall
#
# Aliases: flush, purge

# ── Setup ─────────────────────────────────────────────────────────────────────
set -euo pipefail

INSTALL_DIR="$HOME/.g8ldfish"
BIN_DIR="$HOME/.local/bin"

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

# ── Remove Launchers ──────────────────────────────────────────────────────────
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

# ── Remove Install Tree ───────────────────────────────────────────────────────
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
