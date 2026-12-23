#!/usr/bin/env bash
# Copyright Advanced Micro Devices, Inc.
#
# SPDX-License-Identifier: MIT
#
# HPC Assistant — teardown script.
# Stops all services, removes data, config, and Claude Code integration.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
# shellcheck source=config.sh
source "$SCRIPT_DIR/config.sh"

echo "╔══════════════════════════════════════════╗"
echo "║   HPC Assistant — Teardown               ║"
echo "╚══════════════════════════════════════════╝"
echo ""
echo "This will remove ALL data, services, and configuration."
echo ""
read -rp "Are you sure? Type 'yes' to confirm: " CONFIRM
if [[ "$CONFIRM" != "yes" ]]; then
  echo "Aborted."
  exit 0
fi
echo ""

# ── Load config if it exists (best-effort) ────────────────────────────────────

detect_container_runtime || true

if [[ -f "$CONFIG_FILE" ]]; then
  # shellcheck source=/dev/null
  source "$CONFIG_FILE" 2>/dev/null || true
fi

# ── 1. Stop Singularity/Apptainer instances ──────────────────────────────────

echo "── Stopping services ──"

if [[ -n "${CONTAINER_RT:-}" ]]; then
  for instance in aitta-proxy chroma-mcp; do
    if is_instance_running "$instance" 2>/dev/null; then
      $CONTAINER_RT instance stop "$instance" && echo "  Stopped $instance"
    else
      echo "  $instance not running"
    fi
  done
else
  echo "  No container runtime found, skipping instance cleanup"
fi
echo ""

# ── 2. Remove agent framework integration ─────────────────────────────────────

echo "── Removing agent framework integration ──"

# Every framework, not the one named in config.env: a project can hold files from
# more than one, and this is a full uninstall.
remove_claude_code_project "$PROJECT_DIR"
remove_opencode_project "$PROJECT_DIR"
# This one parses JSON the user can edit and stops rather than guess. Refusing the
# project's files must not also abandon the credentials and config below.
remove_grok_build_project "$PROJECT_DIR" || {
  echo "  WARNING: left the Grok Build files in place; .cursor/ holds JSON the guard" >&2
  echo "           could not read. Fix that file and re-run to remove them." >&2
}
echo ""

# ── 3. Remove knowledge base and documentation ──────────────────────────────

echo "── Removing data ──"

if [[ "${KB_BACKEND:-local-chroma}" == "remote-mcp" ]]; then
  # SITE_REMOTE_MCP_URL is not set here: teardown never calls get_site_config, and
  # save_config stopped persisting the URL on the grounds that it is a cluster fact.
  # This printed "unknown" every time. The registrations removed above are the part
  # that matters, so say that instead of naming a URL we do not have.
  echo "  Knowledge base was a remote MCP; nothing local to remove."
fi

# Always try the well-known local paths in case a previous run used them. That
# includes the shared, pre-namespacing location: installs older than per-site
# directories wrote $DEFAULT_DATA_DIR/chroma_data itself, and only a config.env
# carrying an explicit CHROMA_DATA_DIR would have reached it.
# Every site, not just the configured one: this is a full uninstall, and it also
# deletes the config directory and credentials outright. Leaving another site's
# index behind would contradict the banner.
removed_chroma=false
LEGACY_CHROMA="$DEFAULT_DATA_DIR/chroma_data"

# An explicit CHROMA_DATA_DIR from config.env can point anywhere, so honour it first.
if [[ -n "${CHROMA_DATA_DIR:-}" && -d "${CHROMA_DATA_DIR}" ]]; then
  rm -rf "${CHROMA_DATA_DIR}"
  echo "  Removed chroma data: ${CHROMA_DATA_DIR}"
  removed_chroma=true
fi

# Then every per-site index under the shared parent.
if [[ -d "$LEGACY_CHROMA" ]]; then
  for site_index in "$LEGACY_CHROMA"/*; do
    [[ -d "$site_index" ]] || continue
    rm -rf "$site_index"
    echo "  Removed chroma data: $site_index"
    removed_chroma=true
  done
  # Installs older than per-site namespacing wrote the index into chroma_data
  # itself, so the parent may hold one directly as well.
  if [[ -f "$LEGACY_CHROMA/chroma.sqlite3" ]]; then
    echo "  Removed chroma data: $LEGACY_CHROMA (pre-namespacing layout)"
    removed_chroma=true
  fi
  rm -rf "$LEGACY_CHROMA"
fi
[[ "$removed_chroma" == "true" ]] || echo "  No chroma data found (skipped)"

# Only remove a clone. DOCS_DIR is free text from the setup prompt, so it can
# name a directory of hand-written files -- the repository's own docs/ among
# them. A clone always has .git; that is what makes this safe to rm -rf.
# The second path is the pre-namespacing location, for the same reason as chroma.
# Every site's clone, for the same reason as the indexes above. Only a clone is
# removed: DOCS_DIR is free text from the setup prompt and can name a directory of
# hand-written files. A clone always has .git; that is what makes this safe.
removed_docs=false
for DOCS in "${DOCS_DIR:-}" "$DEFAULT_DATA_DIR/docs"/* "$DEFAULT_DATA_DIR/docs"; do
  [[ -n "$DOCS" && -d "$DOCS" ]] || continue
  if [[ -d "$DOCS/.git" ]]; then
    rm -rf "$DOCS"
    echo "  Removed documentation: $DOCS"
    removed_docs=true
  elif [[ "$DOCS" != "$DEFAULT_DATA_DIR/docs" ]]; then
    echo "  Left $DOCS alone: not a documentation clone (no .git)"
    removed_docs=true
  fi
done
rmdir "$DEFAULT_DATA_DIR/docs" 2>/dev/null \
  && echo "  Removed empty $DEFAULT_DATA_DIR/docs" || true
[[ "$removed_docs" == "true" ]] || echo "  No documentation found (skipped)"
echo ""

# ── 4. Remove configuration and credentials ──────────────────────────────────

echo "── Removing configuration ──"

if [[ -d "$CONFIG_DIR" ]]; then
  rm -rf "$CONFIG_DIR"
  echo "  Removed $CONFIG_DIR"
else
  echo "  No config directory found (skipped)"
fi
echo ""

# ── 5. Remove data directory if empty ─────────────────────────────────────────

if [[ -d "$DEFAULT_DATA_DIR" ]]; then
  rmdir "$DEFAULT_DATA_DIR" 2>/dev/null && echo "  Removed empty $DEFAULT_DATA_DIR" || true
fi

# ── 6. Unset environment variables ────────────────────────────────────────────

echo "── Unsetting environment variables ──"
unset ANTHROPIC_API_KEY ANTHROPIC_BASE_URL ANTHROPIC_MODEL ANTHROPIC_AUTH_TOKEN
unset AITTA_API_BASE AITTA_TOKEN TARGET_MODEL
unset CUSTOM_API_BASE CUSTOM_API_KEY CUSTOM_MODEL
echo "  Cleared ANTHROPIC_*, AITTA_*, and CUSTOM_* variables for this shell"
echo ""

# ── Done ──────────────────────────────────────────────────────────────────────

echo "╔══════════════════════════════════════════╗"
echo "║   Teardown complete                      ║"
echo "╚══════════════════════════════════════════╝"
echo ""
echo "Removed:"
echo "  - Singularity instances (aitta-proxy, chroma-mcp)"
echo "  - Generated agent config (.claude/skills/, .opencode/skills/, .cursor/skills/, CLAUDE.md, AGENTS.md, opencode.json)"
echo "  - Knowledge base (chroma data)"
echo "  - Documentation clone"
echo "  - Config and credentials (~/.config/hpc-assistant/)"
echo ""
echo "NOT removed (manual cleanup if desired):"
echo "  - Committed repo files (e.g. .claude/settings.json)"
echo "  - SIF container images (in ${DEFAULT_SIF_DIR})"
echo "  - Claude Code / OpenCode binaries"
echo "  - This repository"
