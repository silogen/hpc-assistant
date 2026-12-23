#!/usr/bin/env bash
# Copyright Advanced Micro Devices, Inc.
#
# SPDX-License-Identifier: MIT
#
# HPC Assistant — unified setup script.
# Run on a login node. All Python dependencies run inside Singularity containers.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
# shellcheck source=config.sh
source "$SCRIPT_DIR/config.sh"

echo "╔══════════════════════════════════════════╗"
echo "║   HPC Assistant — Setup                  ║"
echo "╚══════════════════════════════════════════╝"
echo ""
echo "This script configures the HPC Assistant on a login node."
echo "Press Enter to accept defaults shown in [brackets]."
echo ""

# ── 1. Prerequisites ──────────────────────────────────────────────────────────
# A container runtime is detected later, and only when this setup will start one.

# ── 2. HPC site selection ────────────────────────────────────────────────────

select_hpc_site
echo ""

# ── 3. Agent framework ───────────────────────────────────────────────────────
# Before inference, so a framework that brings its own models never collects a
# credential or starts the proxy — including when the site defaults are accepted.

select_agent_framework
echo ""

# ── 4. Quick-start defaults ──────────────────────────────────────────────────

echo "Default settings for ${HPC_SITE}:"
if [[ "${SITE_KB_BACKEND:-}" == "local-chroma" ]]; then
  echo "  Knowledge base : Local ChromaDB (collection: ${SITE_COLLECTION})"
  echo "    Docs         : ${SITE_DOCS_REPO} (${SITE_DOCS_SUBPATH}/${SITE_DOCS_GLOB})"
elif [[ "${SITE_KB_BACKEND:-}" == "none" ]]; then
  echo "  Knowledge base : none (site skills only; no knowledge-base server)"
else
  echo "  Knowledge base : ${SITE_REMOTE_MCP_DESCRIPTION:-remote MCP} (${SITE_REMOTE_MCP_NAME:-unknown})"
fi
if framework_brings_own_models; then
  echo "  Inference      : $(framework_inference_summary)"
else
  # From the site, not a two-armed case over hardcoded values: a site declaring
  # custom-openai used to fall through and be advertised as Aitta.
  inference_defaults "${SITE_DEFAULT_INFERENCE:-anthropic}"
  echo "  Inference      : $(inference_label "${SITE_DEFAULT_INFERENCE:-anthropic}")"
  echo "    API base URL : ${INF_API_BASE}"
  echo "    Model        : ${INF_MODEL}"
fi
echo ""
read -rp "Use these defaults? [Y/n]: " choice
case "$choice" in
  ""|Y|y) USE_DEFAULTS="true" ;;
  *)      USE_DEFAULTS="false" ;;
esac
# Declining the defaults means the answers that follow should be used. Without this
# the wizard still copied the site's finished opencode.json, discarding the endpoint
# and model the user had just typed — the exact coupling splitting the flag was meant
# to remove.
USE_SITE_FILES="$USE_DEFAULTS"
export USE_SITE_FILES
echo ""

# ── 5. Knowledge-base backend ────────────────────────────────────────────────
# Sites with a managed remote MCP (e.g. LUMI) always use it — don't ask.

if [[ -n "${SITE_KB_BACKEND:-}" ]]; then
  KB_BACKEND="$SITE_KB_BACKEND"
elif [[ "${SITE_HAS_REMOTE_MCP:-false}" == "true" ]]; then
  KB_BACKEND="remote-mcp"
elif [[ "$USE_DEFAULTS" == "true" ]]; then
  KB_BACKEND="remote-mcp"
else
  select_knowledge_base
  echo ""
fi

# ── 6. Inference backend ─────────────────────────────────────────────────────

if framework_assign_own_inference; then
  : # The framework brings its own models. Nothing here is asked or started.
elif [[ "$USE_DEFAULTS" == "true" ]]; then
  # The backend and its values both come from the site. Accepting the defaults should
  # give what the previous screen advertised, so this resolves them the same way.
  INFERENCE_BACKEND="${SITE_DEFAULT_INFERENCE:-anthropic}"
  inference_defaults "$INFERENCE_BACKEND"
  case "$INFERENCE_BACKEND" in
    anthropic)
      ANTHROPIC_BASE_URL="$INF_API_BASE"
      ANTHROPIC_MODEL="$INF_MODEL"
      read_secret "Anthropic API key: " ANTHROPIC_API_KEY
      ;;
    aitta)
      AITTA_API_BASE="$INF_API_BASE"
      TARGET_MODEL="$INF_MODEL"
      PROXY_PORT="$INF_PROXY_PORT"
      read_secret "Aitta API token: " AITTA_TOKEN
      ;;
    custom-openai)
      # A site may default to its own endpoint, but only if it says which model —
      # there is no conventional default for someone else's server. Erroring here
      # beats dropping the user into the full three-way menu they just declined: that
      # would re-offer backends they did not ask about, and the answers would then be
      # discarded, because accepting defaults also means copying the site's shipped
      # agent config.
      if [[ -z "$INF_MODEL" ]]; then
        echo "ERROR: this site declares defaults.inference = custom-openai but no" >&2
        echo "       defaults.inference.model, so there is no endpoint to default to." >&2
        echo "       Add that key to its site.conf, or answer n to configure by hand." >&2
        exit 1
      fi
      CUSTOM_API_BASE="$INF_API_BASE"
      CUSTOM_MODEL="$INF_MODEL"
      PROXY_PORT="$INF_PROXY_PORT"
      read_secret "API key (blank if the endpoint needs none): " CUSTOM_API_KEY
      CUSTOM_API_KEY="${CUSTOM_API_KEY:-$PLACEHOLDER_API_KEY}"
      ;;
    *)
      # The old code fell through to aitta, so a typo in defaults.inference produced a
      # working config for the wrong backend. Now it stops, because nothing after this
      # point would prompt for a credential or write a provider block.
      echo "ERROR: unknown defaults.inference '$INFERENCE_BACKEND' in this site." >&2
      echo "       Expected: anthropic, aitta, or custom-openai." >&2
      exit 1
      ;;
  esac
  echo ""
else
  select_inference_backend
  echo ""
fi

# ── 7. Optional skills ───────────────────────────────────────────────────────
# Asked even when using site defaults so GEAK and similar extras stay opt-in.

load_saved_optional_skills
select_optional_skills

# ── 8. Paths ─────────────────────────────────────────────────────────────────

if uses_local_chroma || uses_litellm_proxy; then
  detect_container_runtime
  echo "Container runtime: $CONTAINER_RT"
  echo ""
fi

echo "── Container images (SIF files) ──"
echo "Build instructions are in the README. Provide paths to pre-built SIF files."
echo ""

if [[ "$USE_DEFAULTS" == "true" ]]; then
  # The proxy is only for an OpenAI-compatible backend behind a framework that
  # does not speak that API. Anthropic (Frontier's default) talks to the API directly.
  if uses_litellm_proxy; then
    read -rp "Path to aitta-proxy.sif [$DEFAULT_SIF_DIR/aitta-proxy.sif]: " INPUT
    AITTA_PROXY_SIF="${INPUT:-$DEFAULT_SIF_DIR/aitta-proxy.sif}"
  else
    AITTA_PROXY_SIF=""
  fi
  # A site pinned to local-chroma (Frontier) still needs these paths when the
  # user accepts defaults; otherwise the docs clone has nowhere to go.
  if uses_local_chroma; then
    BUILD_DB_SIF="$DEFAULT_SIF_DIR/build-db.sif"
    CHROMA_MCP_SIF="$DEFAULT_SIF_DIR/chroma-mcp.sif"
    CHROMA_DATA_DIR="$(site_chroma_data_dir)"
    DOCS_DIR="$(site_docs_dir)"
  else
    BUILD_DB_SIF=""
    CHROMA_MCP_SIF=""
    CHROMA_DATA_DIR=""
    DOCS_DIR=""
  fi
else
  if uses_litellm_proxy; then
    read -rp "Path to aitta-proxy.sif [$DEFAULT_SIF_DIR/aitta-proxy.sif]: " INPUT
    AITTA_PROXY_SIF="${INPUT:-$DEFAULT_SIF_DIR/aitta-proxy.sif}"
  else
    AITTA_PROXY_SIF=""
  fi

  if uses_local_chroma; then
    read -rp "Path to build-db.sif [$DEFAULT_SIF_DIR/build-db.sif]: " INPUT
    BUILD_DB_SIF="${INPUT:-$DEFAULT_SIF_DIR/build-db.sif}"

    read -rp "Path to chroma-mcp.sif [$DEFAULT_SIF_DIR/chroma-mcp.sif]: " INPUT
    CHROMA_MCP_SIF="${INPUT:-$DEFAULT_SIF_DIR/chroma-mcp.sif}"

    echo ""
    echo "── Data directories ──"

    read -rp "Path for chroma database [$(site_chroma_data_dir)]: " INPUT
    CHROMA_DATA_DIR="${INPUT:-$(site_chroma_data_dir)}"

    read -rp "Path for documentation clone [$(site_docs_dir)]: " INPUT
    DOCS_DIR="${INPUT:-$(site_docs_dir)}"
  else
    BUILD_DB_SIF=""
    CHROMA_MCP_SIF=""
    CHROMA_DATA_DIR=""
    DOCS_DIR=""
  fi
fi
echo ""

# ── 9. Build knowledge base ──────────────────────────────────────────────────

echo "── Knowledge base setup ──"

if [[ "$KB_BACKEND" == "remote-mcp" ]]; then
  echo "Using managed remote MCP for $HPC_SITE:"
  echo "  Name : $SITE_REMOTE_MCP_NAME"
  echo "  URL  : $SITE_REMOTE_MCP_URL"
  echo "  Tool : $SITE_REMOTE_MCP_TOOL"
  echo "Skipping local docs clone, build-db, and chroma-mcp instance."
elif [[ "$KB_BACKEND" == "none" ]]; then
  echo "No knowledge-base server for $HPC_SITE. The agent uses the installed site skills."
elif ! uses_local_chroma; then
  echo "$AGENT_FRAMEWORK is not connected to a local ChromaDB, so the knowledge base is not"
  echo "built. Skipping local docs clone, build-db, and chroma-mcp instance."
else
  DOCS_SOURCE_DIR="$DOCS_DIR"
  if [[ -n "$SITE_DOCS_SUBPATH" ]]; then
    DOCS_SOURCE_DIR="$DOCS_DIR/$SITE_DOCS_SUBPATH"
  fi

  if [[ ! -d "$DOCS_DIR" ]]; then
    echo "Cloning $HPC_SITE documentation..."
    git clone "$SITE_DOCS_REPO" "$DOCS_DIR"
  fi

  mkdir -p "$CHROMA_DATA_DIR"

  if [[ -d "$DOCS_SOURCE_DIR" ]] && [[ -f "$BUILD_DB_SIF" ]]; then
    if [[ -n "${SITE_DOCS_GLOB:-}" && -n "${SITE_DOCS_FILE_TYPE:-}" && -n "${SITE_COLLECTION:-}" ]]; then
      DOC_GLOB="$SITE_DOCS_GLOB"
      DOC_FILE_TYPE="$SITE_DOCS_FILE_TYPE"
      COLLECTION="$SITE_COLLECTION"
      echo "Building chroma knowledge base with $HPC_SITE defaults..."
      echo "  Glob: $DOC_GLOB  |  File type: $DOC_FILE_TYPE  |  Collection: $COLLECTION"
    else
      echo "Building chroma knowledge base..."
      read -rp "Glob pattern [$SITE_DOCS_GLOB]: " INPUT
      DOC_GLOB="${INPUT:-$SITE_DOCS_GLOB}"
      read -rp "File type [$SITE_DOCS_FILE_TYPE]: " INPUT
      DOC_FILE_TYPE="${INPUT:-$SITE_DOCS_FILE_TYPE}"
      read -rp "Collection name [$SITE_COLLECTION]: " INPUT
      COLLECTION="${INPUT:-$SITE_COLLECTION}"
    fi

    $CONTAINER_RT run \
      --bind "$DOCS_SOURCE_DIR:$CONTAINER_DOCS_MOUNT" \
      --bind "$CHROMA_DATA_DIR:$CONTAINER_CHROMA_MOUNT" \
      "$BUILD_DB_SIF" \
      "$CONTAINER_DOCS_MOUNT" "$DOC_GLOB" "$CONTAINER_CHROMA_MOUNT" \
      --file-type "$DOC_FILE_TYPE" --collection "$COLLECTION" \
      --chunk-size 1000 --chunk-overlap 200 --batch-size 200

    echo "Knowledge base built at $CHROMA_DATA_DIR"
  elif [[ ! -f "$BUILD_DB_SIF" ]]; then
    echo "WARNING: build-db.sif not found at $BUILD_DB_SIF — skipping knowledge base build."
    echo "Build it later with: bash $SCRIPT_DIR/setup.sh  (or see README)"
  else
    echo "Skipping knowledge base build (no documentation directory)."
  fi
fi
echo ""

# ── 10. Start services ───────────────────────────────────────────────────────

echo "── Starting services ──"
mkdir -p "$LOG_DIR"

if uses_local_chroma; then
  if [[ -f "$CHROMA_MCP_SIF" ]]; then
    start_chroma_mcp
  else
    echo "  WARNING: chroma-mcp.sif not found — skipping. Knowledge base MCP will not be available."
  fi
fi

if uses_litellm_proxy; then
  if [[ -f "$AITTA_PROXY_SIF" ]]; then
    start_inference_proxy
  else
    echo "  WARNING: aitta-proxy.sif not found — skipping. Build it first (see README)."
  fi
elif [[ "$INFERENCE_BACKEND" == "aitta" ]] || [[ "$INFERENCE_BACKEND" == "custom-openai" ]]; then
  framework_proxy_unused_note
fi
echo ""

# ── 11. Configure agent framework ────────────────────────────────────────────

echo "── Configuring agent framework ──"

export SETUP_DIR="$SCRIPT_DIR"
FORCE_CONFIG_OVERWRITE=true

configure_agent_project "$PROJECT_DIR" announce
echo ""

# ── 12. Save configuration ───────────────────────────────────────────────────

save_credentials
save_config
echo "Configuration saved to $CONFIG_FILE"
echo "Credentials saved to $CREDENTIALS_FILE (mode 600)"

# ── Summary ───────────────────────────────────────────────────────────────────

echo ""
echo "╔══════════════════════════════════════════╗"
echo "║   Setup complete                         ║"
echo "╚══════════════════════════════════════════╝"
echo ""
echo "  HPC site        : $HPC_SITE"
echo "  Knowledge base  : $KB_BACKEND"
if [[ "$KB_BACKEND" == "remote-mcp" ]]; then
  echo "                    $SITE_REMOTE_MCP_NAME -> $SITE_REMOTE_MCP_URL"
elif [[ "$KB_BACKEND" == "none" ]]; then
  echo "                    none (site skills only)"
else
  echo "                    chroma data: $CHROMA_DATA_DIR"
fi
echo "  Inference       : $(inference_summary)"
if [[ "$INFERENCE_BACKEND" == "custom-openai" ]]; then
  echo "                    $CUSTOM_API_BASE ($CUSTOM_MODEL)"
fi
echo "  Agent framework : $AGENT_FRAMEWORK"
echo "  Skills          : $SITE_SKILLS"
if [[ -n "${ENABLED_OPTIONAL_SKILLS:-}" ]]; then
  echo "  Optional skills : $ENABLED_OPTIONAL_SKILLS"
else
  echo "  Optional skills : (none — re-run setup or hpc-assistant-init --with-skill NAME)"
fi
if uses_litellm_proxy; then
  echo "  Inference proxy : ${PROXY_HOST:-unknown}:${PROXY_PORT:-8001}"
fi
echo ""
framework_next_steps setup
