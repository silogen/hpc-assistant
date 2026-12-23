# Copyright Advanced Micro Devices, Inc.
#
# SPDX-License-Identifier: MIT
#
# Claude Code: project setup, local-mode permissions, the hpc bridge, launch and teardown.
# Sourced by config.sh — do not execute directly.

register_claude_remote_mcp() {
  if [[ "${KB_BACKEND:-local-chroma}" != "remote-mcp" ]]; then
    return 0
  fi
  if ! command -v claude &>/dev/null; then
    echo "  WARNING: claude CLI not found — skipping MCP registration." >&2
    return 0
  fi
  echo "  Registering remote MCP '$SITE_REMOTE_MCP_NAME' with Claude Code..."
  claude mcp remove "$SITE_REMOTE_MCP_NAME" 2>/dev/null || true
  claude mcp add --transport http "$SITE_REMOTE_MCP_NAME" "$SITE_REMOTE_MCP_URL"
}

register_claude_chroma_mcp() {
  if ! command -v claude &>/dev/null; then
    echo "  WARNING: claude CLI not found — skipping chroma MCP registration." >&2
    return 0
  fi
  if [[ -z "${CONTAINER_RT:-}" || -z "${CHROMA_MCP_SIF:-}" || -z "${CHROMA_DATA_DIR:-}" ]]; then
    echo "  WARNING: chroma MCP not registered — container runtime or SIF path is unset." >&2
    return 0
  fi
  echo "  Registering chroma MCP with Claude Code..."
  claude mcp remove chroma 2>/dev/null || true
  claude mcp add chroma \
    -- "$CONTAINER_RT" exec \
    --bind "${CHROMA_DATA_DIR}:${CONTAINER_CHROMA_MOUNT}" \
    "$CHROMA_MCP_SIF" \
    uvx --with 'pydantic<2.14' chroma-mcp \
    --client-type persistent \
    --data-dir "$CONTAINER_CHROMA_MOUNT"
}

configure_claude_code_project() {
  local project_dir="$1"
  local claude_skills_dir="$project_dir/.claude/skills"

  echo "Configuring Claude Code in: $project_dir"
  install_site_skills "$claude_skills_dir"

  if [[ "${KB_BACKEND:-local-chroma}" == "remote-mcp" ]]; then
    register_claude_remote_mcp
  elif [[ "${KB_BACKEND:-}" == "local-chroma" ]]; then
    register_claude_chroma_mcp
  fi

  if _should_write_file "$project_dir/CLAUDE.md"; then
    copy_site_system_prompt "$project_dir/CLAUDE.md"
    echo "  Wrote CLAUDE.md"
  else
    echo "  Skipping CLAUDE.md (already exists; use --force to overwrite)"
  fi
}

# Claude Code's equivalent of the OpenCode overlay above. MCP tools are named
# mcp__{server}__{tool}; `mcp__hpc__*` matches every tool from the bridge.
apply_local_claude_permission_overlay() {
  local settings="$1"
  mkdir -p "$(dirname "$settings")"

  HPC_SETUP_DIR="$SETUP_DIR" python3 -I - "$settings" <<'PYEOF'
import json, os, sys
sys.path.append(os.environ["HPC_SETUP_DIR"])
import hpc_json_file

path = sys.argv[1]
cfg = {}
if os.path.exists(path):
    with open(path) as handle:
        loaded = json.load(handle)
    if isinstance(loaded, dict):
        cfg = loaded

perms = cfg.setdefault("permissions", {})
if not isinstance(perms, dict):
    perms = {}
    cfg["permissions"] = perms
ask = perms.get("ask")
if not isinstance(ask, list):
    ask = []
    perms["ask"] = ask
rule = "mcp__hpc__*"
if rule not in ask and "mcp__hpc" not in ask:
    ask.append(rule)
# File tools refuse paths outside the working directory instead of prompting.
perms["blockReadsOutsideWorkingDirectories"] = True
deny = perms.get("deny")
if not isinstance(deny, list):
    deny = []
    perms["deny"] = deny
for rule in (
    "Bash(ls *)",
    "Bash(cat *)",
    "Bash(find *)",
    "Bash(grep *)",
    "Bash(* /*)",
    "Bash(* ..)",
    "Bash(* ../*)",
    "Bash(* ~*)",
    "Edit(opencode.json)",
    "Write(opencode.json)",
    "Edit(.hpc-assistant.json)",
    "Write(.hpc-assistant.json)",
    "Edit(AGENTS.md)",
    "Write(AGENTS.md)",
    "Edit(CLAUDE.md)",
    "Write(CLAUDE.md)",
    "Edit(.claude/settings.json)",
    "Write(.claude/settings.json)",
):
    if rule not in deny:
        deny.append(rule)

hpc_json_file.write(path, cfg)
PYEOF
}

# The hpc bridge in .mcp.json. Called by register_hpc_mcp_server.
register_claude_hpc_mcp() {
  local project_dir="$1" target="$1/.mcp.json"
  shift

  HPC_SETUP_DIR="$SETUP_DIR" python3 -I - "$target" "$@" <<'PYEOF'
import json, os, sys
sys.path.append(os.environ["HPC_SETUP_DIR"])
import hpc_json_file

path = sys.argv[1]
argv = sys.argv[2:]

config = {}
if os.path.exists(path):
    with open(path) as handle:
        config = json.load(handle)

servers = config.setdefault("mcpServers", {})
servers["hpc"] = {"command": argv[0], "args": argv[1:]}

hpc_json_file.write(path, config)
PYEOF
}

launch_claude_code() {
  CLAUDE_ARGS=()

  # Build system prompt — describes the KB tool that was wired up at setup time.
  if [[ "$KB_BACKEND" == "none" ]]; then
    SYSTEM_PROMPT="You are an HPC assistant. For every task, follow this priority order:
1. Check relevant SKILLs available to you. If there are relevant SKILLs, use them to answer the task.
2. This site has no documentation knowledge-base server. Stay within the installed skills, and say when you are going beyond them.
3. If no skill applies, check whether any other available MCP tools can address the task, and use them if applicable.
4. Only then reason from general knowledge — and clearly state that your answer is based on general knowledge rather than site documentation."
  else
    if [[ "$KB_BACKEND" == "remote-mcp" ]]; then
      KB_DESCRIPTION="the \`${SITE_REMOTE_MCP_TOOL}\` tool from the \`${SITE_REMOTE_MCP_NAME}\` MCP server"
    else
      KB_DESCRIPTION="the chroma MCP tool"
    fi
    SYSTEM_PROMPT="You are an HPC assistant. For every task, follow this priority order:
1. Check relevant SKILLs available to you. If there are relevant SKILLs, use them to answer the task.
2. Query ${KB_DESCRIPTION} first to check whether the HPC documentation knowledge base contains information relevant to the task. If it does, base your answer on those results.
3. If the knowledge base returns no useful results, check whether any other available MCP tools or skills can address the task, and use them if applicable.
4. Only if neither the knowledge base nor any tool is applicable, reason through the task using your own knowledge — and clearly state that your answer is based on general knowledge rather than the site-specific documentation."
  fi

  CLAUDE_ARGS+=(--append-system-prompt "$SYSTEM_PROMPT")

  echo "Launching Claude Code..."
  echo "  Working directory: $PROJECT_DIR"
  echo ""

  cd "$PROJECT_DIR"
  case "$INFERENCE_BACKEND" in
    aitta|custom-openai)
      # The LiteLLM proxy exposes whichever OpenAI-compatible endpoint is
      # configured under the single deployment name `aitta` (see
      # setup/aitta-proxy/config.yaml). Point both the main and the background
      # "small/fast" model at it so every request maps to that deployment.
      resolve_openai_endpoint
      exec env \
        ANTHROPIC_BASE_URL="http://${PROXY_HOST}:${PROXY_PORT}" \
        ANTHROPIC_API_KEY="${ENDPOINT_API_KEY}" \
        ANTHROPIC_AUTH_TOKEN="${ENDPOINT_API_KEY}" \
        ANTHROPIC_MODEL="aitta" \
        ANTHROPIC_SMALL_FAST_MODEL="aitta" \
        claude "${CLAUDE_ARGS[@]}"
      ;;
    anthropic)
      exec env \
        ANTHROPIC_BASE_URL="${ANTHROPIC_BASE_URL}" \
        ANTHROPIC_API_KEY="${ANTHROPIC_API_KEY}" \
        ANTHROPIC_MODEL="${ANTHROPIC_MODEL}" \
        claude "${CLAUDE_ARGS[@]}"
      ;;
  esac
}

# Printed by hpc-assistant-init when this framework needs the LiteLLM proxy.
warn_claude_code() {
  if uses_litellm_proxy; then
    echo "WARNING: Claude Code + $INFERENCE_BACKEND requires the LiteLLM proxy (aitta-proxy.sif)."
    echo "         OpenCode talks to OpenAI-compatible endpoints directly, but Claude"
    echo "         Code only speaks the Anthropic API, so requests must go through the proxy."
    if [[ ! -f "$AITTA_PROXY_SIF" ]]; then
      echo "         SIF not found at: $AITTA_PROXY_SIF"
      echo "         Build/pull it (see README) or pass --sif-path, then run:"
      echo "             bash $SETUP_DIR/setup.sh     # save endpoint credentials"
      echo "             bash $SETUP_DIR/launch.sh    # starts the proxy + Claude Code"
    fi
    echo ""
  fi
}

remove_claude_code_project() {
  local project_dir="$1"

  if command -v claude &>/dev/null; then
    echo "  Removing knowledge-base MCP registrations from Claude Code..."
    claude mcp remove chroma 2>/dev/null && echo "  Removed chroma MCP" || echo "  chroma MCP not registered (skipped)"
    # Remove any per-site remote MCP that setup.sh may have added. Every site that
    # declares one, not a hardcoded lumi-aif: with that, tearing down on any other site
    # left its MCP registered and pointing at a knowledge base the project no longer has.
    for mcp_name in $(all_site_remote_mcp_names); do
      claude mcp remove "$mcp_name" 2>/dev/null \
        && echo "  Removed $mcp_name MCP" \
        || echo "  $mcp_name MCP not registered (skipped)"
    done
  else
    echo "  Claude Code not found (skipped)"
  fi

  # Remove only what setup generated (skills + CLAUDE.md). The committed
  # .claude/settings.json (and the .claude/ dir itself) is left in place.
  if [[ -d "$project_dir/.claude/skills" ]]; then
    rm -rf "$project_dir/.claude/skills"
    echo "  Removed $project_dir/.claude/skills/"
    rmdir "$project_dir/.claude" 2>/dev/null && echo "  Removed empty $project_dir/.claude/" || true
  fi

  if [[ -f "$project_dir/CLAUDE.md" ]]; then
    rm -f "$project_dir/CLAUDE.md"
    echo "  Removed $project_dir/CLAUDE.md"
  fi
}

# $1 is "init" or "setup". $2 is the project directory (init).
claude_code_next_steps() {
  local context="$1" project_dir="${2:-}"
  case "$context" in
    init)
      if uses_litellm_proxy; then
        echo "  # Claude Code + $INFERENCE_BACKEND runs through the LiteLLM proxy; launch.sh starts it."
        echo "  bash $SETUP_DIR/setup.sh     # one-time: pull aitta-proxy.sif + save credentials"
        echo "  bash $SETUP_DIR/launch.sh    # starts the proxy (hosted_vllm) + Claude Code"
      else
        echo "  export ANTHROPIC_API_KEY=<your-key>"
        echo "  claude    # or: bash $SETUP_DIR/launch.sh (after saving credentials via setup.sh)"
      fi
      ;;
    setup)
      echo "To launch the assistant:"
      echo "  bash $SETUP_DIR/launch.sh"
      echo ""
      echo "Or use Claude Code directly from the project directory:"
      echo "  cd $PROJECT_DIR && claude"
      echo ""
      echo "From any other directory, add this project as context:"
      echo "  claude --add-dir $PROJECT_DIR"
      ;;
  esac
}
