#!/usr/bin/env bash
# Copyright Advanced Micro Devices, Inc.
#
# SPDX-License-Identifier: MIT
#
# HPC Assistant — launch script.
# Ensures services are running and starts the configured agent framework.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
# shellcheck source=config.sh
source "$SCRIPT_DIR/config.sh"

# A container is required only for a local ChromaDB or the LiteLLM proxy.
load_config

if uses_local_chroma || uses_litellm_proxy; then
  detect_container_runtime
fi

echo "HPC Assistant — launching ($HPC_SITE / $KB_BACKEND / $(inference_summary) / $AGENT_FRAMEWORK)"
echo ""

# ── Ensure services are running ──────────────────────────────────────────────

mkdir -p "$LOG_DIR"

echo "Checking services..."

if uses_local_chroma && [[ -n "${CHROMA_MCP_SIF:-}" ]] && [[ -f "$CHROMA_MCP_SIF" ]]; then
  start_chroma_mcp
elif [[ "$KB_BACKEND" == "local-chroma" ]] && ! uses_local_chroma; then
  echo "  $AGENT_FRAMEWORK is not connected to the local ChromaDB; not starting it."
elif [[ "$KB_BACKEND" == "remote-mcp" ]]; then
  echo "  Knowledge base served by remote MCP (${SITE_REMOTE_MCP_NAME} -> ${SITE_REMOTE_MCP_URL}); no local instance to start."
elif [[ "$KB_BACKEND" == "none" ]]; then
  echo "  No knowledge-base server for $HPC_SITE."
fi

if uses_litellm_proxy && [[ -n "${AITTA_PROXY_SIF:-}" ]] && [[ -f "$AITTA_PROXY_SIF" ]]; then
  start_inference_proxy

  # Update config if proxy host changed (different login node)
  save_config
fi

echo ""

# ── Launch agent ─────────────────────────────────────────────────────────────

launch_agent
