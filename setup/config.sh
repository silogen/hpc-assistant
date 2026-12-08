#!/usr/bin/env bash
# Copyright Advanced Micro Devices, Inc.
#
# SPDX-License-Identifier: MIT
#
# Shared configuration for HPC Assistant setup and launch scripts.
# Sourced by setup.sh and launch.sh — do not execute directly.

PROJECT_DIR="${PROJECT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
SETUP_DIR="${SETUP_DIR:-$PROJECT_DIR/setup}"
SKILLS_DIR="${SKILLS_DIR:-$PROJECT_DIR/skills}"

# The MCP bridge must resolve from this file's location, not $PROJECT_DIR, because
# hpc-assistant-init installs into an arbitrary project directory.
HPC_MCP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/hpc-mcp"

CONFIG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/hpc-assistant"
CONFIG_FILE="$CONFIG_DIR/config.env"
CREDENTIALS_FILE="$CONFIG_DIR/credentials.env"
LOG_DIR="$CONFIG_DIR/logs"

DEFAULT_DATA_DIR="$HOME/.local/share/hpc-assistant"
DEFAULT_SIF_DIR="$DEFAULT_DATA_DIR/sif"
DEFAULT_CHROMA_DATA_DIR="$DEFAULT_DATA_DIR/chroma_data"
DEFAULT_DOCS_DIR="$DEFAULT_DATA_DIR/docs"

CONTAINER_CHROMA_MOUNT="/workspace/chroma_data"
CONTAINER_DOCS_MOUNT="/workspace/docs"

# Custom OpenAI-compatible endpoint (own or local LLM API).
DEFAULT_CUSTOM_API_BASE="http://localhost:8000/v1"
# OpenAI client libraries require a non-empty key even when the server ignores it.
PLACEHOLDER_API_KEY="no-key-required"

# ── Container runtime detection ───────────────────────────────────────────────
detect_container_runtime() {
  if command -v apptainer &>/dev/null; then
    CONTAINER_RT="apptainer"
  elif command -v singularity &>/dev/null; then
    CONTAINER_RT="singularity"
  else
    echo "ERROR: Neither singularity nor apptainer found in PATH." >&2
    return 1
  fi
}

# ── HPC site configuration ───────────────────────────────────────────────────
# Sets: SITE_DOCS_REPO, SITE_DOCS_SUBPATH, SITE_DOCS_GLOB, SITE_DOCS_FILE_TYPE,
#       SITE_COLLECTION, SITE_SKILLS, SITE_OPTIONAL_SKILLS, SITE_SLURM_SKILL,
#       SITE_DEFAULT_INFERENCE, and (optionally) SITE_HAS_REMOTE_MCP,
#       SITE_REMOTE_MCP_*, SITE_KB_BACKEND.
# SITE_KB_BACKEND, when set, is the only knowledge-base choice for that site and
# is written to KB_BACKEND. An empty SITE_KB_BACKEND leaves KB_BACKEND to the caller.
# SITE_DEFAULT_INFERENCE is what "use these defaults" selects: aitta or anthropic.
get_site_config() {
  local site="$1"

  # Reset optional fields so a previous site's values don't leak.
  SITE_HAS_REMOTE_MCP="false"
  SITE_REMOTE_MCP_NAME=""
  SITE_REMOTE_MCP_URL=""
  SITE_REMOTE_MCP_TOOL=""
  SITE_REMOTE_MCP_DESCRIPTION=""
  SITE_OPTIONAL_SKILLS=""
  SITE_KB_BACKEND=""
  SITE_SLURM_SKILL=""
  SITE_DEFAULT_INFERENCE="aitta"

  case "$site" in
    LUMI|lumi)
      SITE_DOCS_REPO="https://github.com/Lumi-supercomputer/lumi-userguide.git"
      SITE_DOCS_SUBPATH="docs"
      SITE_DOCS_GLOB="**/*.md"
      SITE_DOCS_FILE_TYPE="markdown"
      SITE_COLLECTION="LUMI_documentation"
      SITE_SKILLS="profiling energy-profiling lumi-resource-management lumi-slurm-job-management"
      SITE_OPTIONAL_SKILLS="geak-optimization"
      SITE_SLURM_SKILL="lumi-slurm-job-management"
      # LUMI AI Factory provides a public, regularly-updated MCP serve
      # over the LUMI Docs and LUMI AI Guide knowledge base.
      # https://docs.lumi-supercomputer.eu/laif/software/agent-infrastructure/#mcp-serve
      SITE_HAS_REMOTE_MCP="true"
      SITE_REMOTE_MCP_NAME="lumi-aif"
      SITE_REMOTE_MCP_URL="https://lumi-aif-agents.2.rahtiapp.fi/mcp"
      SITE_REMOTE_MCP_TOOL="retrieve_docs"
      SITE_REMOTE_MCP_DESCRIPTION="LUMI AI Factory MCP (LUMI Docs + LUMI AI Guide, managed by CSC)"
      SITE_DEFAULT_INFERENCE="aitta"
      ;;
    FRONTIER|frontier)
      # OLCF Frontier User Guide. The repo also documents other OLCF systems;
      # index only this file.
      # https://github.com/olcf/olcf-user-docs/blob/master/systems/frontier_user_guide.rst
      # Loaded as plain text: build_db.py's olcf example does the same, and the
      # container does not install the unstructured rst extra.
      SITE_DOCS_REPO="https://github.com/olcf/olcf-user-docs.git"
      SITE_DOCS_SUBPATH="systems"
      SITE_DOCS_GLOB="frontier_user_guide.rst"
      SITE_DOCS_FILE_TYPE="text"
      SITE_COLLECTION="FRONTIER_documentation"
      SITE_SKILLS="profiling energy-profiling frontier-resource-management frontier-slurm-job-management frontier-frequency-power-capping"
      SITE_OPTIONAL_SKILLS="geak-optimization"
      SITE_SLURM_SKILL="frontier-slurm-job-management"
      SITE_KB_BACKEND="local-chroma"
      # Aitta is the LUMI inference service. Frontier talks to Anthropic directly.
      SITE_DEFAULT_INFERENCE="anthropic"
      ;;
    *)
      echo "Unknown site: $site" >&2
      return 1
      ;;
  esac

  if [[ -n "$SITE_KB_BACKEND" ]]; then
    KB_BACKEND="$SITE_KB_BACKEND"
  fi
}

# ── Interactive helpers ────────────────────────────────────────────────────────

read_secret() {
  local prompt="$1" result="" cha
  printf '%s' "$prompt"
  while IFS= read -rs -n1 char; do
    if [[ -z "$char" ]]; then
      break
    elif [[ "$char" == $'\x7f' || "$char" == $'\b' ]]; then
      if [[ -n "$result" ]]; then
        result="${result%?}"
        printf '\b \b'
      fi
    else
      result+="$char"
      printf '*'
    fi
  done
  echo ""
  eval "$2=\$result"
}

# ── Interactive menus ─────────────────────────────────────────────────────────

select_hpc_site() {
  echo "Select your HPC site:"
  echo "  1) LUMI"
  echo "  2) Frontier (OLCF)"
  read -rp "Choice [1]: " choice
  case "$choice" in
    1|"") HPC_SITE="LUMI" ;;
    2)    HPC_SITE="FRONTIER" ;;
    *) echo "Invalid choice." >&2; exit 1 ;;
  esac
  get_site_config "$HPC_SITE"
}

# Pick where the HPC documentation knowledge base comes from.
# Sets KB_BACKEND to either "remote-mcp" or "local-chroma".
select_knowledge_base() {
  echo ""
  echo "Select the knowledge-base backend:"
  if [[ "${SITE_HAS_REMOTE_MCP:-false}" == "true" ]]; then
    echo "  1) Remote MCP — ${SITE_REMOTE_MCP_DESCRIPTION}"
    echo "       ${SITE_REMOTE_MCP_URL}"
    echo "       (recommended: nothing to build, host, or maintain)"
    echo "  2) Local ChromaDB — clone docs and build a vector index on this system"
    read -rp "Choice [1-2, default 1]: " choice
    case "$choice" in
      ""|1) KB_BACKEND="remote-mcp" ;;
      2)    KB_BACKEND="local-chroma" ;;
      *) echo "Invalid choice." >&2; exit 1 ;;
    esac
  else
    echo "  1) Local ChromaDB — clone docs and build a vector index on this system"
    read -rp "Choice [1]: " choice
    case "$choice" in
      ""|1) KB_BACKEND="local-chroma" ;;
      *) echo "Invalid choice." >&2; exit 1 ;;
    esac
  fi
}

select_inference_backend() {
  echo ""
  echo "Select inference backend:"
  echo "  1) Aitta inference service"
  echo "  2) Anthropic API (direct)"
  echo "  3) Custom OpenAI-compatible endpoint (own/local LLM API)"
  read -rp "Choice [1-3]: " choice
  case "$choice" in
    1)
      INFERENCE_BACKEND="aitta"
      read -rp "Aitta API base URL [https://aitta-api.csc.fi/openai/v1]: " INPUT
      AITTA_API_BASE="${INPUT:-https://aitta-api.csc.fi/openai/v1}"

      read_secret "Aitta API token: " AITTA_TOKEN

      # Known default models are listed in setup/aitta-proxy/config.yaml.
      echo "  (Known models are listed in setup/aitta-proxy/config.yaml)"
      read -rp "Target model [Qwen/Qwen3.6-27B]: " INPUT
      TARGET_MODEL="${INPUT:-Qwen/Qwen3.6-27B}"

      read -rp "Proxy port [8001]: " INPUT
      PROXY_PORT="${INPUT:-8001}"
      ;;
    2)
      INFERENCE_BACKEND="anthropic"
      read_secret "Anthropic API key: " ANTHROPIC_API_KEY
      read -rp "Base URL [https://api.anthropic.com]: " INPUT
      ANTHROPIC_BASE_URL="${INPUT:-https://api.anthropic.com}"
      read -rp "Model [claude-sonnet-4-6]: " INPUT
      ANTHROPIC_MODEL="${INPUT:-claude-sonnet-4-6}"
      ;;
    3)
      INFERENCE_BACKEND="custom-openai"
      echo ""
      echo "Any endpoint exposing the OpenAI /chat/completions API works here"
      echo "(vLLM, llama.cpp, Ollama, TGI, LiteLLM, a site-hosted gateway, ...)."
      echo "Include the API version path, e.g. http://localhost:8000/v1"
      echo ""
      read -rp "API base URL [$DEFAULT_CUSTOM_API_BASE]: " INPUT
      CUSTOM_API_BASE="${INPUT:-$DEFAULT_CUSTOM_API_BASE}"

      echo "  (Leave empty for a local server that does not check the key.)"
      read_secret "API key: " CUSTOM_API_KEY
      CUSTOM_API_KEY="${CUSTOM_API_KEY:-$PLACEHOLDER_API_KEY}"

      # No default: the model id must match what the endpoint actually serves.
      CUSTOM_MODEL=""
      while [[ -z "$CUSTOM_MODEL" ]]; do
        read -rp "Model id (as served by the endpoint): " CUSTOM_MODEL || {
          echo "No model id provided." >&2
          exit 1
        }
      done

      read -rp "Proxy port [8001]: " INPUT
      PROXY_PORT="${INPUT:-8001}"
      ;;
    *) echo "Invalid choice." >&2; exit 1 ;;
  esac
}

# True when the LiteLLM proxy is required: an OpenAI-compatible backend behind an
# agent that only speaks the Anthropic API (i.e. anything but OpenCode, which
# talks to such endpoints directly).
uses_litellm_proxy() {
  case "${INFERENCE_BACKEND:-}" in
    aitta|custom-openai) [[ "${AGENT_FRAMEWORK:-}" != "opencode" ]] ;;
    *) return 1 ;;
  esac
}

# Resolve the active OpenAI-compatible endpoint into backend-agnostic variables:
# ENDPOINT_API_BASE, ENDPOINT_API_KEY, ENDPOINT_MODEL.
resolve_openai_endpoint() {
  case "${INFERENCE_BACKEND:-}" in
    aitta)
      ENDPOINT_API_BASE="${AITTA_API_BASE:-}"
      ENDPOINT_API_KEY="${AITTA_TOKEN:-}"
      ENDPOINT_MODEL="${TARGET_MODEL:-}"
      ;;
    custom-openai)
      ENDPOINT_API_BASE="${CUSTOM_API_BASE:-}"
      ENDPOINT_API_KEY="${CUSTOM_API_KEY:-$PLACEHOLDER_API_KEY}"
      ENDPOINT_MODEL="${CUSTOM_MODEL:-}"
      ;;
    *)
      echo "ERROR: ${INFERENCE_BACKEND:-<unset>} is not an OpenAI-compatible backend." >&2
      return 1
      ;;
  esac

  if [[ -z "$ENDPOINT_API_BASE" || -z "$ENDPOINT_MODEL" ]]; then
    echo "ERROR: incomplete $INFERENCE_BACKEND configuration (base URL and model are required)." >&2
    echo "       Re-run setup.sh, or fix $CONFIG_FILE / $CREDENTIALS_FILE." >&2
    return 1
  fi
}

select_agent_framework() {
  echo ""
  echo "Select agent framework:"
  echo "  1) Claude Code"
  echo "  2) OpenCode"
  echo "  3) Generic (manual agent configuration)"
  read -rp "Choice [1-3]: " choice
  case "$choice" in
    1) AGENT_FRAMEWORK="claude-code" ;;
    2) AGENT_FRAMEWORK="opencode" ;;
    3) AGENT_FRAMEWORK="generic" ;;
    *) echo "Invalid choice." >&2; exit 1 ;;
  esac
}

# ── Credential persistence ────────────────────────────────────────────────────

save_credentials() {
  mkdir -p "$CONFIG_DIR"
  : > "$CREDENTIALS_FILE"
  chmod 600 "$CREDENTIALS_FILE"

  {
    echo "INFERENCE_BACKEND=$INFERENCE_BACKEND"
    case "$INFERENCE_BACKEND" in
      aitta)
        echo "AITTA_API_BASE=$AITTA_API_BASE"
        echo "AITTA_TOKEN=$AITTA_TOKEN"
        echo "TARGET_MODEL=$TARGET_MODEL"
        if [[ "${AGENT_FRAMEWORK:-}" != "opencode" ]]; then
          echo "PROXY_PORT=$PROXY_PORT"
        fi
        ;;
      anthropic)
        echo "ANTHROPIC_API_KEY=$ANTHROPIC_API_KEY"
        echo "ANTHROPIC_BASE_URL=$ANTHROPIC_BASE_URL"
        echo "ANTHROPIC_MODEL=$ANTHROPIC_MODEL"
        ;;
      custom-openai)
        # Base URL and model are written to config.env by save_config (they are
        # not secrets, and hpc-assistant-init persists them without a key).
        echo "CUSTOM_API_KEY=$CUSTOM_API_KEY"
        if [[ "${AGENT_FRAMEWORK:-}" != "opencode" ]]; then
          echo "PROXY_PORT=$PROXY_PORT"
        fi
        ;;
    esac
  } >> "$CREDENTIALS_FILE"
}

save_config() {
  mkdir -p "$CONFIG_DIR"
  {
    echo "HPC_SITE=$HPC_SITE"
    echo "AGENT_FRAMEWORK=$AGENT_FRAMEWORK"
    echo "INFERENCE_BACKEND=$INFERENCE_BACKEND"
    echo "KB_BACKEND=${KB_BACKEND:-local-chroma}"
    if [[ "${KB_BACKEND:-local-chroma}" == "local-chroma" ]]; then
      echo "CHROMA_DATA_DIR=${CHROMA_DATA_DIR:-}"
      echo "CHROMA_MCP_SIF=${CHROMA_MCP_SIF:-}"
      echo "BUILD_DB_SIF=${BUILD_DB_SIF:-}"
      echo "DOCS_DIR=${DOCS_DIR:-}"
    elif [[ "${KB_BACKEND:-local-chroma}" == "remote-mcp" ]]; then
      echo "REMOTE_MCP_NAME=${SITE_REMOTE_MCP_NAME:-}"
      echo "REMOTE_MCP_URL=${SITE_REMOTE_MCP_URL:-}"
      echo "REMOTE_MCP_TOOL=${SITE_REMOTE_MCP_TOOL:-}"
    fi
    if [[ "$INFERENCE_BACKEND" == "custom-openai" ]]; then
      echo "CUSTOM_API_BASE=${CUSTOM_API_BASE:-}"
      echo "CUSTOM_MODEL=${CUSTOM_MODEL:-}"
    fi
    if [[ "$AGENT_FRAMEWORK" != "opencode" ]]; then
      echo "AITTA_PROXY_SIF=${AITTA_PROXY_SIF:-}"
      echo "PROXY_PORT=${PROXY_PORT:-8001}"
      echo "PROXY_HOST=${PROXY_HOST:-}"
    fi
    echo "ENABLED_OPTIONAL_SKILLS=${ENABLED_OPTIONAL_SKILLS:-}"
    echo "LOCAL_MODE=${LOCAL_MODE:-false}"
    if [[ "${LOCAL_MODE:-false}" == "true" ]]; then
      echo "REMOTE_HOST=${REMOTE_HOST:-}"
      echo "REMOTE_ROOT=${REMOTE_ROOT:-}"
      echo "SLURM_ACCOUNT=${SLURM_ACCOUNT:-}"
      echo "FILE_ACCESS_MODE=${FILE_ACCESS_MODE:-rsync}"
      echo "SSHFS_MOUNTPOINT=${SSHFS_MOUNTPOINT:-}"
    fi
  } > "$CONFIG_FILE"
}

load_config() {
  if [[ ! -f "$CONFIG_FILE" ]]; then
    echo "ERROR: No configuration found at $CONFIG_FILE" >&2
    echo "Run setup.sh first." >&2
    return 1
  fi
  # shellcheck source=/dev/null
  source "$CONFIG_FILE"

  if [[ -f "$CREDENTIALS_FILE" ]]; then
    # shellcheck source=/dev/null
    source "$CREDENTIALS_FILE"
  fi

  get_site_config "$HPC_SITE"

  # Backward-compat: configs written before KB_BACKEND existed are local-chroma.
  KB_BACKEND="${KB_BACKEND:-local-chroma}"
  # Configs written before optional skills existed install none of them.
  ENABLED_OPTIONAL_SKILLS="${ENABLED_OPTIONAL_SKILLS:-}"
}

# ── Agent project configuration (shared by setup.sh and hpc-assistant-init) ───

prepare_system_prompt_vars() {
  COLLECTION="${COLLECTION:-$SITE_COLLECTION}"
  if [[ "${KB_BACKEND:-local-chroma}" == "remote-mcp" ]]; then
    KB_INSTRUCTION="**Query the knowledge base** — use the \`${SITE_REMOTE_MCP_TOOL}\` tool from the \`${SITE_REMOTE_MCP_NAME}\` MCP server (${SITE_REMOTE_MCP_DESCRIPTION}) for site-specific documentation not covered by skills."
  elif [[ "${KB_BACKEND:-local-chroma}" == "none" ]]; then
    KB_INSTRUCTION="**Site documentation** — this site has no knowledge-base server. Use the installed skills, and say when you are going beyond them."
  else
    KB_INSTRUCTION="**Query the knowledge base** — use the chroma MCP tool (collection: \`${COLLECTION}\`) for site-specific documentation not covered by skills."
  fi
}

render_system_prompt() {
  local dest="$1"
  # The baked LUMI prompt names lumi-aif. Other sites render the shared template.
  if [[ "${HPC_SITE}" == "LUMI" && "${USE_DEFAULTS:-false}" == "true" ]]; then
    cp "$SETUP_DIR/templates/lumi-system-prompt.md" "$dest"
  else
    prepare_system_prompt_vars
    sed \
      -e "s|{{HPC_SITE}}|${HPC_SITE}|g" \
      -e "s|{{KB_INSTRUCTION}}|${KB_INSTRUCTION}|g" \
      -e "s|{{SLURM_SKILL}}|${SITE_SLURM_SKILL}|g" \
      "$SETUP_DIR/templates/system-prompt.md" > "$dest"
  fi
}

render_opencode_json() {
  local dest="$1"
  # A custom endpoint has no pre-baked site template by definition — its URL and
  # model come from the user, so always render from the parameterized template.
  # Baked OpenCode files register the LUMI knowledge base. Other sites render the
  # parameterized templates so inference stays the same and mcp stays empty.
  if [[ "${HPC_SITE}" == "LUMI" && "${USE_DEFAULTS:-false}" == "true" ]] && [[ "${INFERENCE_BACKEND:-aitta}" != "custom-openai" ]]; then
    case "${INFERENCE_BACKEND:-aitta}" in
      aitta)     cp "$SETUP_DIR/templates/lumi-opencode-aitta.json" "$dest" ;;
      anthropic) cp "$SETUP_DIR/templates/lumi-opencode-anthropic.json" "$dest" ;;
      *)
        echo "ERROR: Unknown inference backend for OpenCode defaults: ${INFERENCE_BACKEND}" >&2
        return 1
        ;;
    esac
    return 0
  fi

  AITTA_API_BASE="${AITTA_API_BASE:-https://aitta-api.csc.fi/openai/v1}"
  TARGET_MODEL="${TARGET_MODEL:-openai/gpt-oss-120b}"
  ANTHROPIC_MODEL="${ANTHROPIC_MODEL:-claude-sonnet-4-6}"

  local oc_mcp_block="{}"
  if [[ "${KB_BACKEND:-local-chroma}" == "remote-mcp" ]]; then
    oc_mcp_block="{ \"${SITE_REMOTE_MCP_NAME}\": { \"type\": \"remote\", \"url\": \"${SITE_REMOTE_MCP_URL}\", \"enabled\": true } }"
  elif [[ -n "${CONTAINER_RT:-}" && -n "${CHROMA_MCP_SIF:-}" && -n "${CHROMA_DATA_DIR:-}" ]]; then
    # OpenCode starts this process itself, so no chroma-mcp instance is required.
    # The published image CMD exits (Pydantic 2.14 removed eval_type_backport,
    # which mcp==1.6.0 still imports). Pin Pydantic and exec the SIF directly.
    # Servers live under mcp.servers; a numeric timeout is rejected.
    oc_mcp_block="{ \"servers\": { \"chroma\": { \"type\": \"local\", \"command\": [\"${CONTAINER_RT}\", \"exec\", \"--bind\", \"${CHROMA_DATA_DIR}:${CONTAINER_CHROMA_MOUNT}\", \"${CHROMA_MCP_SIF}\", \"uvx\", \"--with\", \"pydantic<2.14\", \"chroma-mcp\", \"--client-type\", \"persistent\", \"--data-dir\", \"${CONTAINER_CHROMA_MOUNT}\"], \"timeout\": { \"startup\": 120000, \"request\": 60000 } } } }"
  fi

  case "${INFERENCE_BACKEND:-aitta}" in
    aitta)
      sed \
        -e "s|{{AITTA_API_BASE}}|${AITTA_API_BASE}|g" \
        -e "s|{{TARGET_MODEL}}|${TARGET_MODEL}|g" \
        -e "s|\"{{OC_MCP_BLOCK}}\"|${oc_mcp_block}|g" \
        "$SETUP_DIR/templates/opencode-aitta.json" > "$dest"
      ;;
    anthropic)
      sed \
        -e "s|{{ANTHROPIC_MODEL}}|${ANTHROPIC_MODEL}|g" \
        -e "s|\"{{OC_MCP_BLOCK}}\"|${oc_mcp_block}|g" \
        "$SETUP_DIR/templates/opencode-anthropic.json" > "$dest"
      ;;
    custom-openai)
      resolve_openai_endpoint || return 1
      sed \
        -e "s|{{CUSTOM_API_BASE}}|${ENDPOINT_API_BASE}|g" \
        -e "s|{{CUSTOM_MODEL}}|${ENDPOINT_MODEL}|g" \
        -e "s|\"{{OC_MCP_BLOCK}}\"|${oc_mcp_block}|g" \
        "$SETUP_DIR/templates/opencode-custom.json" > "$dest"
      ;;
    *)
      echo "ERROR: Unknown inference backend: ${INFERENCE_BACKEND}" >&2
      return 1
      ;;
  esac
}

optional_skill_description() {
  case "$1" in
    geak-optimization)
      echo "GEAK GPU kernel optimizer (AMD Instinct). Extra GEAK install + API key; skip for normal HPC jobs."
      ;;
    *)
      echo "optional skill"
      ;;
  esac
}

is_known_optional_skill() {
  local name="$1" skill
  for skill in ${SITE_OPTIONAL_SKILLS:-}; do
    [[ "$skill" == "$name" ]] && return 0
  done
  return 1
}

is_optional_skill_enabled() {
  local name="$1" skill
  for skill in ${ENABLED_OPTIONAL_SKILLS:-}; do
    [[ "$skill" == "$name" ]] && return 0
  done
  return 1
}

enable_optional_skill() {
  local name="$1"
  if ! is_known_optional_skill "$name"; then
    echo "ERROR: '$name' is not an optional skill for ${HPC_SITE:-this site}." >&2
    echo "Available optional skills: ${SITE_OPTIONAL_SKILLS:-<none>}" >&2
    return 1
  fi
  if is_optional_skill_enabled "$name"; then
    return 0
  fi
  ENABLED_OPTIONAL_SKILLS="${ENABLED_OPTIONAL_SKILLS:+$ENABLED_OPTIONAL_SKILLS }$name"
}

# Read ENABLED_OPTIONAL_SKILLS from an existing config.env without sourcing the
# rest of the file (which would clobber flags already parsed by the caller).
load_saved_optional_skills() {
  [[ -f "$CONFIG_FILE" ]] || return 0
  local val skill kept=""
  val="$(grep -E '^ENABLED_OPTIONAL_SKILLS=' "$CONFIG_FILE" 2>/dev/null | tail -1 | cut -d= -f2- | tr -d '"' || true)"
  ENABLED_OPTIONAL_SKILLS="${val:-}"
  for skill in ${ENABLED_OPTIONAL_SKILLS:-}; do
    if is_known_optional_skill "$skill"; then
      kept="${kept:+$kept }$skill"
    else
      echo "WARNING: ignoring unknown optional skill '$skill'" >&2
    fi
  done
  ENABLED_OPTIONAL_SKILLS="$kept"
}

# Interactive opt-in for SITE_OPTIONAL_SKILLS. Defaults to the current
# ENABLED_OPTIONAL_SKILLS value (empty unless load_saved_optional_skills ran).
select_optional_skills() {
  ENABLED_OPTIONAL_SKILLS="${ENABLED_OPTIONAL_SKILLS:-}"
  if [[ -z "${SITE_OPTIONAL_SKILLS:-}" ]]; then
    ENABLED_OPTIONAL_SKILLS=""
    return 0
  fi

  echo "── Optional skills ──"
  echo "These are not copied into the agent unless you enable them."
  echo ""

  local skill choice default_yes default_prompt selected=""
  for skill in $SITE_OPTIONAL_SKILLS; do
    default_yes=false
    default_prompt="y/N"
    if is_optional_skill_enabled "$skill"; then
      default_yes=true
      default_prompt="Y/n"
    fi
    echo "  $skill — $(optional_skill_description "$skill")"
    read -rp "  Enable $skill? [$default_prompt]: " choice
    case "$choice" in
      Y|y) selected="${selected:+$selected }$skill" ;;
      N|n) ;;
      "")
        if [[ "$default_yes" == "true" ]]; then
          selected="${selected:+$selected }$skill"
        fi
        ;;
      *) echo "Invalid choice." >&2; exit 1 ;;
    esac
    echo ""
  done
  ENABLED_OPTIONAL_SKILLS="$selected"
}

_copy_skill() {
  local dest_root="$1" skill="$2"
  if [[ -d "$SKILLS_DIR/$skill" ]]; then
    echo "  Installing skill: $skill"
    rm -rf "$dest_root/$skill"
    cp -r "$SKILLS_DIR/$skill" "$dest_root/$skill"
  else
    echo "  WARNING: Skill directory not found: $SKILLS_DIR/$skill" >&2
  fi
}

install_site_skills() {
  local dest_root="$1"
  mkdir -p "$dest_root"

  local skill
  for skill in $SITE_SKILLS; do
    _copy_skill "$dest_root" "$skill"
  done

  for skill in ${SITE_OPTIONAL_SKILLS:-}; do
    if is_optional_skill_enabled "$skill"; then
      _copy_skill "$dest_root" "$skill"
    elif [[ -d "$dest_root/$skill" ]]; then
      echo "  Removing disabled optional skill: $skill"
      rm -rf "$dest_root/$skill"
    fi
  done
}

_should_write_file() {
  local path="$1"
  [[ "${FORCE_CONFIG_OVERWRITE:-false}" == "true" ]] || [[ ! -f "$path" ]]
}

configure_opencode_project() {
  local project_dir="$1"
  local oc_skills_dir="$project_dir/.opencode/skills"

  echo "Configuring OpenCode in: $project_dir"
  install_site_skills "$oc_skills_dir"

  if _should_write_file "$project_dir/AGENTS.md"; then
    render_system_prompt "$project_dir/AGENTS.md"
    echo "  Wrote AGENTS.md"
  else
    echo "  Skipping AGENTS.md (already exists; use --force to overwrite)"
  fi

  if _should_write_file "$project_dir/opencode.json"; then
    render_opencode_json "$project_dir/opencode.json"
    echo "  Wrote opencode.json"
  else
    echo "  Skipping opencode.json (already exists; use --force to overwrite)"
  fi
}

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
    render_system_prompt "$project_dir/CLAUDE.md"
    echo "  Wrote CLAUDE.md"
  else
    echo "  Skipping CLAUDE.md (already exists; use --force to overwrite)"
  fi
}

# ── Local mode (agent on the user's machine, cluster over SSH) ─────────────────
# Local mode installs the same skills and system prompt into a project directory on
# the user's own machine, plus a .hpc-assistant.json declaring the remote host,
# project root and the bounds the assistant honours. See docs/LOCAL-MODE.md.

# Only rsync is supported. git and sshfs were designed and partly implemented but neve
# tested end to end, so they are not offered rather than shipped unverified. Re-adding one
# means listing it here, restoring its block in templates/hpc-assistant-local.json, adding
# it to FILE_ACCESS_MODES in hpc-mcp/src/hpc_mcp/config.py, and documenting it in
# docs/LOCAL-MODE.md and the local-mode prompt.
LOCAL_MODE_FILE_ACCESS_MODES="rsync"

local_mode_defaults() {
  LOCAL_ROOT="${LOCAL_ROOT:-$PWD}"
  REMOTE_HOST="${REMOTE_HOST:-lumi}"
  REMOTE_ROOT="${REMOTE_ROOT:-}"
  SLURM_ACCOUNT="${SLURM_ACCOUNT:-}"
  FILE_ACCESS_MODE="${FILE_ACCESS_MODE:-rsync}"
  SSHFS_MOUNTPOINT="${SSHFS_MOUNTPOINT:-$HOME/mnt/$REMOTE_HOST}"
  DEFAULT_PARTITION="${DEFAULT_PARTITION:-small-g}"
}

validate_file_access_mode() {
  local mode="$1"
  for known in $LOCAL_MODE_FILE_ACCESS_MODES; do
    if [[ "$mode" == "$known" ]]; then
      return 0
    fi
  done
  echo "ERROR: Unknown file access mode: $mode" >&2
  echo "       Expected one of: ${LOCAL_MODE_FILE_ACCESS_MODES// /, }" >&2
  return 1
}

# Advisory checks only. Init must still succeed on a machine whose SSH config is not
# finished yet, so nothing here is fatal — but every warning is something that will
# bite the user later, so each one names the fix.
check_local_prerequisites() {
  local host="$1"

  if ! command -v ssh &>/dev/null; then
    echo "  WARNING: ssh not found in PATH — the assistant cannot reach the cluster." >&2
    return 0
  fi

  local resolved=""
  resolved="$(ssh -G "$host" 2>/dev/null | awk '/^hostname /{print $2; exit}')"
  if [[ -z "$resolved" ]]; then
    echo "  WARNING: could not read SSH config for host '$host'." >&2
  elif [[ "$resolved" == "$host" ]]; then
    echo "  WARNING: '$host' does not look like a configured SSH host alias." >&2
    echo "           Add a Host block for it in ~/.ssh/config — see docs/LOCAL-MODE.md." >&2
  fi

  # ControlMaster multiplexing is what keeps the connection profile defensible: without
  # it every single operation opens and authenticates a new SSH connection.
  local controlmaster=""
  controlmaster="$(ssh -G "$host" 2>/dev/null | awk '/^controlmaster /{print $2; exit}')"
  if [[ -z "$controlmaster" || "$controlmaster" == "false" || "$controlmaster" == "no" ]]; then
    echo "  WARNING: ControlMaster is not enabled for '$host'." >&2
    echo "           Without it, each operation opens a new SSH connection — a worse" >&2
    echo "           login-node profile than running on the cluster. Add to ~/.ssh/config:" >&2
    echo "" >&2
    echo "             Host $host" >&2
    echo "                 ControlMaster auto" >&2
    echo "                 ControlPath ~/.ssh/cm-%r@%h:%p" >&2
    echo "                 ControlPersist 10m" >&2
    echo "" >&2
  fi
}

check_sshfs_prerequisites() {
  local mountpoint="$1" local_root="$2"

  if ! command -v sshfs &>/dev/null; then
    echo "  WARNING: sshfs not found in PATH." >&2
    if [[ "$(uname -s)" == "Darwin" ]]; then
      echo "           On macOS this needs macFUSE, which requires a kernel extension and" >&2
      echo "           (on Apple Silicon) reduced-security approval. See docs/LOCAL-MODE.md." >&2
    else
      echo "           Install it with your package manager, e.g. 'apt install sshfs'." >&2
    fi
  fi

  # A mount inside the workspace looks like ordinary local disk to the agent's own
  # file-search tools, which turns every local search into a metadata storm on the
  # cluster. This is the one mistake that undoes the benefit of running locally.
  case "$mountpoint" in
    "$local_root"|"$local_root"/*)
      echo "  WARNING: the sshfs mountpoint is inside the project directory:" >&2
      echo "             mountpoint : $mountpoint" >&2
      echo "             project    : $local_root" >&2
      echo "           The assistant's file-search tools cannot tell a mount from local" >&2
      echo "           disk, so a recursive search would hammer the cluster filesystem." >&2
      echo "           Move the mountpoint outside the project directory." >&2
      ;;
  esac
}

render_hpc_assistant_config() {
  local dest="$1"
  sed \
    -e "s|{{HPC_SITE}}|${HPC_SITE}|g" \
    -e "s|{{REMOTE_HOST}}|${REMOTE_HOST}|g" \
    -e "s|{{REMOTE_ROOT}}|${REMOTE_ROOT}|g" \
    -e "s|{{SLURM_ACCOUNT}}|${SLURM_ACCOUNT}|g" \
    -e "s|{{DEFAULT_PARTITION}}|${DEFAULT_PARTITION}|g" \
    -e "s|{{FILE_ACCESS_MODE}}|${FILE_ACCESS_MODE}|g" \
    -e "s|{{LOCAL_ROOT}}|${LOCAL_ROOT}|g" \
    -e "s|{{SSHFS_MOUNTPOINT}}|${SSHFS_MOUNTPOINT}|g" \
    "$SETUP_DIR/templates/hpc-assistant-local.json" > "$dest"
}

# Nothing in hpc-mcp moves files, so the project needs a transfer command of its own.
# Rendered rather than documented because the exclude list is the only thing standing
# between a routine push and overwriting job output on the cluster.
render_sync_script() {
  local dest="$1"
  sed \
    -e "s|{{REMOTE_HOST}}|${REMOTE_HOST}|g" \
    -e "s|{{REMOTE_ROOT}}|${REMOTE_ROOT}|g" \
    "$SETUP_DIR/templates/sync-to-remote.sh" > "$dest"
  chmod +x "$dest"
}

# The site prompt describes working on the cluster; local mode changes where work
# belongs. Appending keeps one source of truth for the shared HPC safety rules.
append_local_mode_prompt() {
  local dest="$1"
  sed \
    -e "s|{{REMOTE_HOST}}|${REMOTE_HOST}|g" \
    -e "s|{{REMOTE_ROOT}}|${REMOTE_ROOT}|g" \
    "$SETUP_DIR/templates/local-mode-prompt.md" >> "$dest"
}

# OpenCode evaluates bash permissions with the LAST matching rule winning, so the
# overlay works by appending. Four things change in local mode: every hpc-mcp tool
# requires approval, because those calls are the actual cluster traffic; paths
# outside the local project are denied rather than prompted, so the assistant
# cannot wander the laptop; the login-node template's `ls *` / `find *` allows are
# revoked, because they do not honour external_directory; raw SSH and file
# transfer become approval-gated, because otherwise the agent can reach the
# cluster outside every bound this project declares. Searching the working copy
# is Read/Glob/Grep, which external_directory can actually bound.
apply_local_permission_overlay() {
  local oc_config="$1" file_access_mode="$2"

  if [[ ! -f "$oc_config" ]]; then
    echo "  ERROR: opencode.json not found at $oc_config" >&2
    return 1
  fi

  python3 - "$oc_config" "$file_access_mode" <<'PYEOF'
import json, sys

path, file_access_mode = sys.argv[1], sys.argv[2]
with open(path) as f:
    cfg = json.load(f)

permission = cfg.setdefault("permission", {})
# OpenCode names MCP tools `{server}_{tool}`. The bridge is registered as `hpc`.
permission["hpc_*"] = "ask"
# The project directory is the local bound. "ask" still lets the model try, which
# is the behaviour we do not want: refuse without a prompt.
permission["external_directory"] = "deny"

# Policy files live in the project, so "edit": "ask" lets the model rewrite the
# bound if the user approves. Deny those paths; everything else stays on the
# existing catch-all (ask, unless the template already used an object).
edit = permission.get("edit")
if not isinstance(edit, dict):
    permission["edit"] = {"*": edit if edit in ("allow", "ask", "deny") else "ask"}
    edit = permission["edit"]
elif "*" not in edit:
    edit["*"] = "ask"
POLICY_FILES = (
    "opencode.json",
    ".hpc-assistant.json",
    "AGENTS.md",
    "CLAUDE.md",
)
for name in POLICY_FILES:
    for pattern in (name, f"*/{name}"):
        edit.pop(pattern, None)
        edit[pattern] = "deny"

rules = permission.setdefault("bash", {})

def put(pattern, action):
    """Append a rule, moving it last so it takes precedence."""
    rules.pop(pattern, None)
    rules[pattern] = action

# Reaching the cluster outside the declared bounds stays a human decision.
for cmd in ("ssh", "scp", "sftp", "rsync", "sshfs", "fusermount", "umount"):
    put(f"{cmd} *", "ask")

# Read-only version control on the local checkout is cheap and constant; gating it
# just trains the user to approve without reading. Mutating git stays on "git *".
# Both forms are needed: a glob's "*" cannot match the absent space, so "git status *"
# never matches a bare "git status", which is how it is usually typed.
for sub in ("status", "diff", "log", "show", "branch", "remote -v", "rev-parse"):
    put(f"git {sub}", "allow")
    put(f"git {sub} *", "allow")

# The login-node template allows `ls *`, `cat *`, `find *`, and friends. Those
# globs match `ls /elsewhere`, and a bash allow is what actually ran afte
# external_directory denied Read. Deny the path-taking forms; listing the cwd
# has no path argument and cannot leave the project. Subdirectories belong to
# Glob/Read, which do honour external_directory.
for pattern in (
    "ls *",
    "ls -R *",
    "cat *",
    "head *",
    "tail *",
    "wc *",
    "find *",
    "grep *",
    "diff *",
    "du *",
):
    put(pattern, "deny")
for pattern in ("ls", "ls -l", "ls -la", "ls -lh", "ls -1", "ls -al", "ls -F", "ls ."):
    put(pattern, "allow")

# Any other command whose argument is an absolute path, a home path, or `..`.
for pattern in ("* /*", "* ~", "* ~*", "* ~/*", "* ..", "* ../*", "* */..*"):
    put(pattern, "deny")

# Bash must not be a writable back door onto the same files.
for name in POLICY_FILES:
    put(f"* {name}", "deny")
    put(f"* */{name}", "deny")

# Denials are re-appended last so no overlay rule above can ever override them.
for pattern in ("rm -rf *", "chown *", "dd *", "mkfs *", "kill -9 *",
                "killall *", "reboot *", "shutdown *"):
    put(pattern, "deny")

with open(path, "w") as f:
    json.dump(cfg, f, indent=2)
    f.write("\n")
PYEOF
}

# Claude Code's equivalent of the OpenCode overlay above. MCP tools are named
# mcp__{server}__{tool}; `mcp__hpc__*` matches every tool from the bridge.
apply_local_claude_permission_overlay() {
  local settings="$1"
  mkdir -p "$(dirname "$settings")"

  python3 - "$settings" <<'PYEOF'
import json, os, sys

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

with open(path, "w") as handle:
    json.dump(cfg, handle, indent=2)
    handle.write("\n")
PYEOF
}

# The bridge is what makes the bounds in .hpc-assistant.json real rather than advisory,
# so register it as an MCP server for whichever framework is in use. The config path is
# passed explicitly: the server would find it by walking up from its working directory,
# but which directory that is depends on how the agent was launched.
# Builds an array rather than a string: install paths contain spaces often enough that
# splitting a joined command line back apart is a bug waiting to happen.
resolve_hpc_mcp_command() {
  local project_dir="$1" config_path="$project_dir/.hpc-assistant.json"

  if [[ -n "${HPC_MCP_COMMAND:-}" ]]; then
    # An executable named in full is taken as one word, so a path containing a space
    # works — which matters, because the interpreter of a managed virtualenv lands
    # wherever the user keeps their files. Anything else is split on whitespace, which is
    # what makes the multi-word `uvx --from DIR hpc-mcp` form expressible.
    if [[ -x "$HPC_MCP_COMMAND" ]]; then
      HPC_MCP_ARGV=("$HPC_MCP_COMMAND")
    else
      read -r -a HPC_MCP_ARGV <<< "$HPC_MCP_COMMAND"
    fi
  elif command -v hpc-mcp >/dev/null 2>&1; then
    HPC_MCP_ARGV=(hpc-mcp)
  elif command -v uvx >/dev/null 2>&1 && [[ -d "$HPC_MCP_DIR" ]]; then
    HPC_MCP_ARGV=(uvx --from "$HPC_MCP_DIR" hpc-mcp)
  else
    HPC_MCP_ARGV=(hpc-mcp)
    echo "  NOTE: hpc-mcp is not on PATH yet. The bridge is registered anyway;" >&2
    echo "        install it with:  uv tool install '$HPC_MCP_DIR'" >&2
    echo "        or:               pipx install '$HPC_MCP_DIR'" >&2
  fi
  HPC_MCP_ARGV+=(--config "$config_path")
}

register_hpc_mcp_server() {
  local project_dir="$1" framework="${2:-opencode}" target
  local HPC_MCP_ARGV=()

  # A sandboxed agent cannot start the bridge: it runs outside the sandbox and is
  # registered by URL, with the token read from the project.
  if [[ "${SANDBOX_MODE:-false}" != "true" ]]; then
    resolve_hpc_mcp_command "$project_dir"
  fi

  case "$framework" in
    claude-code) target="$project_dir/.mcp.json" ;;
    *)           target="$project_dir/opencode.json" ;;
  esac

  if [[ "$framework" != "claude-code" && ! -f "$target" ]]; then
    echo "  ERROR: opencode.json not found at $target" >&2
    return 1
  fi

  python3 - "$target" "$framework" "${SANDBOX_MODE:-false}" "$SANDBOX_MCP_PORT" \
    "$(sandbox_mcp_url_host)" \
    ${HPC_MCP_ARGV[@]+"${HPC_MCP_ARGV[@]}"} <<'PYEOF'
import json, os, sys

path, framework, sandbox, port, mcp_host = sys.argv[1:6]
argv = sys.argv[6:]

config = {}
if os.path.exists(path):
    with open(path) as handle:
        config = json.load(handle)

if framework == "claude-code":
    servers = config.setdefault("mcpServers", {})
    servers["hpc"] = {"command": argv[0], "args": argv[1:]}
else:
    # An existing knowledge-base server stays; this is an addition, not a replacement.
    servers = config.setdefault("mcp", {})
    if not isinstance(servers, dict):
        servers = {}
        config["mcp"] = servers
    if sandbox == "true":
        servers["hpc"] = {
            "type": "remote",
            # Always host loopback in the project file (host OpenCode + Axis).
            # MicroSandbox guests override via .hpc-assistant/opencode-guest/.
            "url": f"http://{mcp_host}:{port}/mcp",
            "headers": {"X-HPC-MCP-Token": "{file:.hpc-assistant/mcp-token}"},
            "oauth": False,
            "enabled": True,
        }
    else:
        servers["hpc"] = {"type": "local", "command": argv, "enabled": True}

with open(path, "w") as handle:
    json.dump(config, handle, indent=2)
    handle.write("\n")
PYEOF
}

configure_local_project() {
  local project_dir="$1"

  echo "── Configuring local mode ──"
  check_local_prerequisites "$REMOTE_HOST"
  if [[ "$FILE_ACCESS_MODE" == "sshfs" ]]; then
    check_sshfs_prerequisites "$SSHFS_MOUNTPOINT" "$LOCAL_ROOT"
  fi

  if _should_write_file "$project_dir/.hpc-assistant.json"; then
    render_hpc_assistant_config "$project_dir/.hpc-assistant.json"
    echo "  Wrote .hpc-assistant.json"
  else
    echo "  Skipping .hpc-assistant.json (already exists; use --force to overwrite)"
  fi

  if [[ "$FILE_ACCESS_MODE" != "sshfs" ]]; then
    if _should_write_file "$project_dir/sync-to-remote.sh"; then
      render_sync_script "$project_dir/sync-to-remote.sh"
      echo "  Wrote sync-to-remote.sh"
    else
      echo "  Skipping sync-to-remote.sh (already exists; use --force to overwrite)"
    fi
  fi

  local prompt_file
  case "${AGENT_FRAMEWORK:-opencode}" in
    claude-code) prompt_file="$project_dir/CLAUDE.md" ;;
    *)           prompt_file="$project_dir/AGENTS.md" ;;
  esac

  if grep -q '^## Local Mode$' "$prompt_file" 2>/dev/null; then
    echo "  Skipping local-mode section in $(basename "$prompt_file") (already present)"
  else
    append_local_mode_prompt "$prompt_file"
    echo "  Appended local-mode section to $(basename "$prompt_file")"
  fi

  if [[ "${AGENT_FRAMEWORK:-opencode}" == "opencode" ]]; then
    apply_local_permission_overlay "$project_dir/opencode.json" "$FILE_ACCESS_MODE"
    echo "  Applied local-mode permission overlay to opencode.json"
  elif [[ "${AGENT_FRAMEWORK:-opencode}" == "claude-code" ]]; then
    apply_local_claude_permission_overlay "$project_dir/.claude/settings.json"
    echo "  Applied local-mode permission overlay to .claude/settings.json"
  fi

  if register_hpc_mcp_server "$project_dir" "${AGENT_FRAMEWORK:-opencode}"; then
    case "${AGENT_FRAMEWORK:-opencode}" in
      claude-code) echo "  Registered the hpc-mcp bridge in .mcp.json" ;;
      *)           echo "  Registered the hpc-mcp bridge in opencode.json" ;;
    esac
  fi

  mkdir -p "$project_dir/.hpc-assistant"

  if [[ "${SANDBOX_MODE:-false}" == "true" ]]; then
    prepare_sandbox_project "$project_dir"
    prepare_sandbox_inference "$project_dir"
    if grep -q '^## Sandboxed Session$' "$prompt_file" 2>/dev/null; then
      echo "  Skipping sandbox section in $(basename "$prompt_file") (already present)"
    else
      cat "$(sandbox_prompt_template)" >> "$prompt_file"
      echo "  Appended sandbox section to $(basename "$prompt_file")"
    fi
  fi
}

# ── Sandbox mode (AXIS or MicroSandbox on macOS and Linux/WSL) ────────────────
# --local --sandbox prepares a project for a chosen sandbox backend. There is no
# OS-based default: set --sandbox-backend or SANDBOX_BACKEND to axis|microsandbox.
# Both backends share the host bridge on SANDBOX_MCP_PORT with a session token.
# See docs/SANDBOX.md.
#
#   hpc-mcp --config .hpc-assistant.json --transport http --port $SANDBOX_MCP_PORT \
#     --token-file .hpc-assistant/mcp-token
#
# Project opencode.json always uses http://127.0.0.1:$PORT/mcp (host OpenCode + Axis).
# MicroSandbox guests cannot reach the host via guest 127.0.0.1; Sandboxfile sets
# OPENCODE_CONFIG_CONTENT to override mcp.hpc to host.microsandbox.internal. Do not use
# the OpenCode config-dir variable for that override. No mcp-proxy.
#
# SANDBOX_BACKEND is required by hpc-assistant-init when --sandbox is set (CLI flag
# wins over the env). Never infer it from uname.
SANDBOX_MCP_PORT=8765
# macOS AXIS keeps OpenCode outside ~ (Seatbelt deny on home hides everything under it).
SANDBOX_OPENCODE_DIR_MACOS="/Users/Shared/hpc-sandbox/bin"
SANDBOX_OPENCODE_DIR="${SANDBOX_OPENCODE_DIR:-$SANDBOX_OPENCODE_DIR_MACOS}"
SANDBOX_BACKEND="${SANDBOX_BACKEND:-}"
MICROSANDBOX_MCP_HOST="host.microsandbox.internal"

sandbox_mcp_url_host() {
  # Project config is always loopback so unsandboxed host OpenCode keeps working.
  echo "127.0.0.1"
}

sandbox_prompt_template() {
  case "${SANDBOX_BACKEND}" in
    microsandbox) echo "$SETUP_DIR/templates/sandbox-mode-prompt-microsandbox.md" ;;
    *)            echo "$SETUP_DIR/templates/sandbox-mode-prompt.md" ;;
  esac
}

# Host OS tag for AXIS policy templates (macos | linux). Empty on unsupported hosts.
sandbox_axis_os_tag() {
  case "$(uname -s)" in
    Darwin) echo "macos" ;;
    Linux)  echo "linux" ;;
    *)      return 1 ;;
  esac
}

# OpenCode binary path printed in next steps for the chosen backend.
sandbox_opencode_bin() {
  case "${SANDBOX_BACKEND}" in
    microsandbox)
      if [[ -x "${MICROSANDBOX_OPENCODE_BIN_DIR:-$HOME/.local/share/opencode-bin}/opencode" ]]; then
        echo "${MICROSANDBOX_OPENCODE_BIN_DIR:-$HOME/.local/share/opencode-bin}/opencode"
      else
        echo "${HOME}/.opencode/bin/opencode"
      fi
      ;;
    axis)
      case "$(uname -s)" in
        Darwin) echo "${SANDBOX_OPENCODE_DIR}/opencode" ;;
        *)      echo "${HOME}/.opencode/bin/opencode" ;;
      esac
      ;;
    *)
      echo "${HOME}/.opencode/bin/opencode"
      ;;
  esac
}

# AXIS policies differ by host OS and only in the model endpoint within each OS set.
# A custom endpoint's policy is filled in at setup and written outside the project: the
# agent can change any file in the project, so a policy there would let it widen its
# next session.
SANDBOX_POLICY_DIR="$CONFIG_DIR/sandbox"

sandbox_policy_path() {
  local project_dir="$1" id os_tag
  os_tag="$(sandbox_axis_os_tag)" || {
    echo "ERROR: AXIS policies are available on macOS and Linux/WSL only." >&2
    return 1
  }
  case "${INFERENCE_BACKEND:-anthropic}" in
    aitta)
      echo "$SETUP_DIR/templates/axis-opencode-${os_tag}-aitta.yaml"
      ;;
    custom-openai)
      id="$(python3 -c 'import hashlib, sys; print(hashlib.sha256(sys.argv[1].encode()).hexdigest()[:8])' \
        "$(cd "$project_dir" && pwd -P)")"
      echo "$SANDBOX_POLICY_DIR/$(basename "$project_dir")-$id.yaml"
      ;;
    *)
      echo "$SETUP_DIR/templates/axis-opencode-${os_tag}.yaml"
      ;;
  esac
}

sandbox_custom_policy_template() {
  local os_tag
  os_tag="$(sandbox_axis_os_tag)" || return 1
  echo "$SETUP_DIR/templates/axis-opencode-${os_tag}-custom.yaml"
}

# Prints the host and port of a custom endpoint URL. The host goes into the policy as is,
# so anything but a plain host name or IP address is refused.
sandbox_custom_endpoint() {
  python3 - "$1" <<'PYEOF'
import re, sys
from urllib.parse import urlsplit

url = urlsplit(sys.argv[1])
host = url.hostname or ""
try:
    port = url.port or {"http": 80, "https": 443}.get(url.scheme)
except ValueError:
    port = None
if not port or not re.fullmatch(r"[A-Za-z0-9.-]+|[0-9A-Fa-f:]+", host):
    sys.exit(
        "ERROR: --api-base must be an http:// or https:// URL with a host name or IP "
        f"address, got: {sys.argv[1]}"
    )
print(host, port)
PYEOF
}

render_custom_sandbox_policy() {
  local api_base="$1" dest="$2" endpoint host port template
  template="$(sandbox_custom_policy_template)" || return 1
  endpoint="$(sandbox_custom_endpoint "$api_base")" || return 1
  read -r host port <<<"$endpoint"
  mkdir -p "$(dirname "$dest")"
  sed -e "s|{{CUSTOM_HOST}}|$host|" -e "s|{{CUSTOM_PORT}}|$port|" \
    "$template" >"$dest.partial"
  if grep -q '{{' "$dest.partial"; then
    rm -f "$dest.partial"
    echo "  ERROR: $(basename "$template") still has a placeholder after filling in" >&2
    return 1
  fi
  mv "$dest.partial" "$dest"
  echo "  Wrote the sandbox policy for $host:$port to $dest"
}

# AXIS drops API keys from the environment it passes in, so a provider that opencode.json
# gives a key from a variable reads it from .hpc-assistant/api-key instead. Anthropic's
# key is kept by `opencode auth login` and needs neither.
use_sandbox_api_key_file() {
  local project_dir="$1"
  if [[ ! -f "$project_dir/.hpc-assistant/api-key" ]]; then
    (umask 077 && : >"$project_dir/.hpc-assistant/api-key")
    echo "  Created .hpc-assistant/api-key for your API key"
  fi
  python3 - "$project_dir/opencode.json" <<'PYEOF'
import json, sys

path = sys.argv[1]
with open(path) as handle:
    config = json.load(handle)
changed = False
for provider in (config.get("provider") or {}).values():
    options = provider.get("options") or {}
    if str(options.get("apiKey", "")).startswith("{env:"):
        options["apiKey"] = "{file:.hpc-assistant/api-key}"
        changed = True
if changed:
    with open(path, "w") as handle:
        json.dump(config, handle, indent=2)
        handle.write("\n")
PYEOF
}

prepare_sandbox_inference() {
  local project_dir="$1"
  case "${INFERENCE_BACKEND:-anthropic}" in
    aitta)
      use_sandbox_api_key_file "$project_dir"
      ;;
    custom-openai)
      use_sandbox_api_key_file "$project_dir"
      # AXIS needs a policy for a custom model host; MicroSandbox uses
      # --net public,host (via msb-sandbox) instead, so no policy file is written there.
      if [[ "${SANDBOX_BACKEND}" == "axis" ]]; then
        render_custom_sandbox_policy "$CUSTOM_API_BASE" "$(sandbox_policy_path "$project_dir")"
      fi
      ;;
  esac
}

# MicroSandbox virtiofs bind mounts are not executable (guest EACCES even when the
# host file is +x on ext4). Stage a Linux-native copy under ~/.local/share/opencode-bin
# and let Sandboxfile patches.copy_file install it into the guest rootfs.
MICROSANDBOX_OPENCODE_BIN_DIR="${MICROSANDBOX_OPENCODE_BIN_DIR:-$HOME/.local/share/opencode-bin}"

_microsandbox_path_on_windows_mount() {
  case "$(readlink -f "$1" 2>/dev/null || echo "$1")" in
    /mnt/[a-zA-Z]/*|/mnt/[a-zA-Z]) return 0 ;;
    *) return 1 ;;
  esac
}

ensure_microsandbox_opencode_bin() {
  local dest_dir="$MICROSANDBOX_OPENCODE_BIN_DIR"
  local dest="$dest_dir/opencode"
  local src="" candidate

  if _microsandbox_path_on_windows_mount "$dest_dir"; then
    echo "  ERROR: OpenCode stage dir is on a Windows mount ($dest_dir)." >&2
    echo "         Set MICROSANDBOX_OPENCODE_BIN_DIR to a Linux filesystem path" >&2
    echo "         (for example under /home/\$USER/.local/share)." >&2
    return 1
  fi

  for candidate in \
    "${OPENCODE_BIN:-}" \
    "$HOME/.opencode/bin/opencode" \
    "$(command -v opencode 2>/dev/null || true)"; do
    [[ -n "$candidate" && -f "$candidate" ]] || continue
    if _microsandbox_path_on_windows_mount "$candidate"; then
      echo "  Skipping Windows-mounted OpenCode at $candidate"
      continue
    fi
    src="$candidate"
    break
  done

  # Last resort: copy from /mnt/c into the Linux stage dir (read is fine; exec mount is not).
  if [[ -z "$src" ]]; then
    for candidate in \
      "${OPENCODE_BIN:-}" \
      "$HOME/.opencode/bin/opencode" \
      "$(command -v opencode 2>/dev/null || true)"; do
      [[ -n "$candidate" && -f "$candidate" ]] || continue
      src="$candidate"
      break
    done
  fi

  if [[ -z "$src" ]]; then
    echo "  ERROR: OpenCode binary not found. Install OpenCode, then re-run" >&2
    echo "         hpc-assistant-local-setup --sandbox --sandbox-backend microsandbox" >&2
    echo "         (expect ~/.opencode/bin/opencode)." >&2
    return 1
  fi

  mkdir -p "$dest_dir"
  if [[ -f "$dest" ]] && cmp -s "$src" "$dest" 2>/dev/null; then
    chmod +x "$dest"
    echo "  OpenCode guest binary ready at $dest"
    return 0
  fi
  cp -f "$src" "$dest"
  chmod +x "$dest"
  if [[ ! -x "$dest" ]]; then
    echo "  ERROR: could not chmod +x $dest" >&2
    return 1
  fi
  echo "  Staged OpenCode for MicroSandbox at $dest (from $src)"
}

write_microsandbox_sandboxfile() {
  local project_dir="$1" dest="$1/Sandboxfile"
  if [[ -f "$dest" && "${FORCE_CONFIG_OVERWRITE:-false}" != "true" ]]; then
    echo "  Skipping Sandboxfile (already exists; use --force to overwrite)"
    return 0
  fi
  cp "$SETUP_DIR/templates/microsandbox-Sandboxfile" "$dest"
  echo "  Wrote Sandboxfile"
}

# Reference copy of the guest mcp.hpc override (Sandboxfile ships the same JSON in
# OPENCODE_CONFIG_CONTENT). Do not point OPENCODE_CONFIG_DIR here — that made OpenCode
# resolve `{file:.hpc-assistant/mcp-token}` under opencode-guest/ (ENOENT → TUI 500) and
# still left project opencode.json's 127.0.0.1 as the hpc URL.
write_microsandbox_guest_opencode_overlay() {
  local project_dir="$1"
  local dest_dir="$project_dir/.hpc-assistant/opencode-guest"
  local dest="$dest_dir/opencode.json"
  mkdir -p "$dest_dir"
  if [[ -f "$dest" && "${FORCE_CONFIG_OVERWRITE:-false}" != "true" ]]; then
    echo "  Skipping .hpc-assistant/opencode-guest/opencode.json (already exists; use --force to overwrite)"
    return 0
  fi
  python3 - "$dest" "$SANDBOX_MCP_PORT" "$MICROSANDBOX_MCP_HOST" <<'PYEOF'
import json, sys

dest, port, host = sys.argv[1:4]
config = {
    "mcp": {
        "hpc": {
            "type": "remote",
            "url": f"http://{host}:{port}/mcp",
            # Absolute path matches Sandboxfile OPENCODE_CONFIG_CONTENT (HOME is
            # .hpc-assistant/home inside the guest, so relative refs break).
            "headers": {
                "X-HPC-MCP-Token": "{file:/workspace/.hpc-assistant/mcp-token}"
            },
            "oauth": False,
            "enabled": True,
        }
    }
}
with open(dest, "w", encoding="utf-8") as handle:
    json.dump(config, handle, indent=2)
    handle.write("\n")
PYEOF
  echo "  Wrote .hpc-assistant/opencode-guest/opencode.json ($MICROSANDBOX_MCP_HOST; runtime uses OPENCODE_CONFIG_CONTENT)"
}

# The project carries what a session needs: the token the bridge checks on every request,
# and a home for OpenCode (its login, sessions and caches) with your git name and email.
# The folder stays out of git because the login holds your API key; sync-to-remote.sh
# already leaves it out. On MicroSandbox, also write Sandboxfile + guest MCP overlay.
prepare_sandbox_project() {
  local state_dir="$1/.hpc-assistant"
  local sandbox_home="$state_dir/home" key value

  mkdir -p "$sandbox_home"
  chmod 700 "$sandbox_home"
  if [[ ! -s "$state_dir/mcp-token" ]]; then
    (umask 077 && python3 -c 'import secrets; print(secrets.token_urlsafe(32))' >"$state_dir/mcp-token")
    echo "  Wrote .hpc-assistant/mcp-token"
  fi
  if [[ ! -f "$state_dir/.gitignore" ]]; then
    printf '*\n' >"$state_dir/.gitignore"
  fi
  if [[ ! -f "$sandbox_home/.gitconfig" ]] && command -v git >/dev/null 2>&1; then
    for key in user.name user.email; do
      value="$(git config --global --get "$key" 2>/dev/null || true)"
      if [[ -n "$value" ]]; then
        git config --file "$sandbox_home/.gitconfig" "$key" "$value"
      fi
    done
  fi
  echo "  Prepared .hpc-assistant/home as OpenCode's home inside the sandbox"
  # Only the chosen backend's artifacts are written. On --force backend switch the
  # other backend's files (AXIS policies / Sandboxfile) are left in place.
  if [[ "${SANDBOX_BACKEND}" == "microsandbox" ]]; then
    ensure_microsandbox_opencode_bin || return 1
    write_microsandbox_sandboxfile "$1"
    write_microsandbox_guest_opencode_overlay "$1"
  elif [[ "${SANDBOX_BACKEND}" == "axis" ]]; then
    # Record the policy path so axis-sandbox can find it without re-deriving OS/inference.
    local policy
    policy="$(sandbox_policy_path "$1")" || return 1
    printf '%s\n' "$policy" >"$state_dir/axis-policy"
    echo "  Wrote .hpc-assistant/axis-policy → $policy"
  fi
}

save_module_init_config() {
  mkdir -p "$CONFIG_DIR"
  LOCAL_MODE="${LOCAL_MODE:-false}"
  HPC_SITE="${HPC_SITE:-LUMI}"
  AGENT_FRAMEWORK="${AGENT_FRAMEWORK:-opencode}"
  INFERENCE_BACKEND="${INFERENCE_BACKEND:-aitta}"
  KB_BACKEND="${KB_BACKEND:-remote-mcp}"
  get_site_config "$HPC_SITE"
  save_config
}

# ── Service management helpers ────────────────────────────────────────────────

is_instance_running() {
  [[ -n "${CONTAINER_RT:-}" ]] || return 1
  $CONTAINER_RT instance list 2>/dev/null | awk 'NR>1 {print $1}' | grep -qx "$1"
}

is_proxy_reachable() {
  local host="$1" port="$2"
  # LiteLLM exposes an unauthenticated liveness probe at /health/liveliness.
  curl -sf --connect-timeout 3 "http://${host}:${port}/health/liveliness" > /dev/null 2>&1
}

# Clone the site docs and build the local Chroma index when it is not already
# there. Uses the default SIF and data paths unless the caller set them.
# OpenCode launches chroma-mcp from the SIF; this does not start an instance.
ensure_local_chroma_kb() {
  detect_container_runtime || return 1
  BUILD_DB_SIF="${BUILD_DB_SIF:-$DEFAULT_SIF_DIR/build-db.sif}"
  CHROMA_MCP_SIF="${CHROMA_MCP_SIF:-$DEFAULT_SIF_DIR/chroma-mcp.sif}"
  CHROMA_DATA_DIR="${CHROMA_DATA_DIR:-$DEFAULT_CHROMA_DATA_DIR}"
  DOCS_DIR="${DOCS_DIR:-$DEFAULT_DOCS_DIR}"
  export BUILD_DB_SIF CHROMA_MCP_SIF CHROMA_DATA_DIR DOCS_DIR CONTAINER_RT

  if [[ ! -f "$BUILD_DB_SIF" || ! -f "$CHROMA_MCP_SIF" ]]; then
    echo "ERROR: local Chroma images not found." >&2
    echo "  build-db   : $BUILD_DB_SIF" >&2
    echo "  chroma-mcp : $CHROMA_MCP_SIF" >&2
    echo "Pull them once, then re-run init:" >&2
    echo "  mkdir -p \"$DEFAULT_SIF_DIR\" && cd \"$DEFAULT_SIF_DIR\"" >&2
    echo "  $CONTAINER_RT build build-db.sif docker://docker.io/amdenterpriseai/hpc-assistant:build-db-latest" >&2
    echo "  $CONTAINER_RT build chroma-mcp.sif docker://docker.io/amdenterpriseai/hpc-assistant:chroma-mcp-latest" >&2
    return 1
  fi

  if [[ -d "$CHROMA_DATA_DIR" ]] && [[ -n "$(ls -A "$CHROMA_DATA_DIR" 2>/dev/null || true)" ]]; then
    echo "  Chroma index already present at $CHROMA_DATA_DIR"
    return 0
  fi

  if [[ -z "${SITE_DOCS_REPO:-}" ]]; then
    echo "ERROR: $HPC_SITE has no documentation repository configured." >&2
    return 1
  fi

  local docs_source="$DOCS_DIR"
  if [[ -n "${SITE_DOCS_SUBPATH:-}" ]]; then
    docs_source="$DOCS_DIR/$SITE_DOCS_SUBPATH"
  fi

  if [[ ! -d "$DOCS_DIR" ]]; then
    echo "  Cloning $HPC_SITE documentation..."
    mkdir -p "$(dirname "$DOCS_DIR")"
    git clone "$SITE_DOCS_REPO" "$DOCS_DIR"
  fi

  mkdir -p "$CHROMA_DATA_DIR"
  echo "  Building Chroma index (collection: ${SITE_COLLECTION})..."
  $CONTAINER_RT run \
    --bind "$docs_source:$CONTAINER_DOCS_MOUNT" \
    --bind "$CHROMA_DATA_DIR:$CONTAINER_CHROMA_MOUNT" \
    "$BUILD_DB_SIF" \
    "$CONTAINER_DOCS_MOUNT" "$SITE_DOCS_GLOB" "$CONTAINER_CHROMA_MOUNT" \
    --file-type "$SITE_DOCS_FILE_TYPE" --collection "$SITE_COLLECTION" \
    --chunk-size 1000 --chunk-overlap 200 --batch-size 200
  echo "  Knowledge base built at $CHROMA_DATA_DIR"
}

start_chroma_mcp() {
  if is_instance_running "chroma-mcp"; then
    echo "  chroma-mcp instance already running."
    return 0
  fi
  echo "  Starting chroma-mcp instance..."
  $CONTAINER_RT instance start \
    --bind "$CHROMA_DATA_DIR:$CONTAINER_CHROMA_MOUNT" \
    "$CHROMA_MCP_SIF" chroma-mcp
}

# Starts the LiteLLM proxy (aitta-proxy.sif) in front of the configured
# OpenAI-compatible endpoint — Aitta or a user-supplied one. The container reads
# AITTA_* variable names, so the resolved endpoint is passed under those names;
# the image itself is generic and needs no rebuild for a custom endpoint.
start_inference_proxy() {
  local host port
  host="$(hostname)"
  port="${PROXY_PORT:-8001}"

  resolve_openai_endpoint || return 1

  if is_proxy_reachable "$host" "$port"; then
    echo "  aitta-proxy already reachable on ${host}:${port}."
    PROXY_HOST="$host"
    return 0
  fi

  if [[ -n "${PROXY_HOST:-}" ]] && is_proxy_reachable "$PROXY_HOST" "$port"; then
    echo "  aitta-proxy reachable on saved host ${PROXY_HOST}:${port}."
    return 0
  fi

  echo "  Starting aitta-proxy (LiteLLM -> ${ENDPOINT_API_BASE}) on ${host}:${port}..."

  if is_instance_running "aitta-proxy"; then
    $CONTAINER_RT instance stop aitta-proxy 2>/dev/null || true
  fi

  # LiteLLM routes by provider prefix. Use `hosted_vllm/` (not `openai/`) fo
  # OpenAI-compatible backends, for two reasons:
  #   1. The `openai` provider routes Anthropic /v1/messages through the OpenAI
  #      Responses API (/responses), which such backends rarely implement;
  #      hosted_vllm goes straight to /chat/completions.
  #   2. The `openai` provider strips a leading `openai/` from the model name,
  #      mangling ids like `openai/gpt-oss-120b` into `gpt-oss-120b`.
  #      hosted_vllm forwards the model id verbatim.
  local litellm_model="hosted_vllm/${ENDPOINT_MODEL}"

  # Belt-and-suspenders: also force the chat-completions bridge in case someone
  # switches back to an `openai/`-prefixed model. Harmless for hosted_vllm.
  # See BerriAI/litellm#28756 (the YAML setting is not reliably loaded).
  local force_chat="LITELLM_USE_CHAT_COMPLETIONS_URL_FOR_ANTHROPIC_MESSAGES=true"

  $CONTAINER_RT instance start \
    --env "AITTA_API_BASE=$ENDPOINT_API_BASE" \
    --env "AITTA_TOKEN=$ENDPOINT_API_KEY" \
    --env "LITELLM_MODEL=$litellm_model" \
    --env "$force_chat" \
    "$AITTA_PROXY_SIF" aitta-proxy

  nohup $CONTAINER_RT exec \
    --env "AITTA_API_BASE=$ENDPOINT_API_BASE" \
    --env "AITTA_TOKEN=$ENDPOINT_API_KEY" \
    --env "LITELLM_MODEL=$litellm_model" \
    --env "$force_chat" \
    instance://aitta-proxy \
    litellm --config /app/config.yaml --host 0.0.0.0 --port "$port" \
    > "$LOG_DIR/aitta-proxy.log" 2>&1 &
  disown

  echo "  Waiting for aitta-proxy to become ready..."
  local attempts=0
  while [[ $attempts -lt 60 ]]; do
    if is_proxy_reachable "$host" "$port"; then
      PROXY_HOST="$host"
      echo "  aitta-proxy running on ${host}:${port}"
      return 0
    fi
    sleep 1
    attempts=$((attempts + 1))
  done

  echo "  WARNING: aitta-proxy did not respond within 60s. Check $LOG_DIR/aitta-proxy.log" >&2
  PROXY_HOST="$host"
}

stop_services() {
  echo "Stopping services..."
  if is_instance_running "aitta-proxy"; then
    $CONTAINER_RT instance stop aitta-proxy && echo "  Stopped aitta-proxy."
  fi
  if is_instance_running "chroma-mcp"; then
    $CONTAINER_RT instance stop chroma-mcp && echo "  Stopped chroma-mcp."
  fi
}
