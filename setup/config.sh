#!/usr/bin/env bash
# Copyright Advanced Micro Devices, Inc.
#
# SPDX-License-Identifier: MIT
#
# Shared configuration for HPC Assistant setup and launch scripts.
# Sourced by setup.sh, launch.sh, teardown.sh and hpc-assistant-init — do not
# execute directly. Each framework's install, launch and teardown is a file in
# frameworks/, sourced at the bottom of this file. Adding a framework is a new
# file there, a line in framework_menu_entries, and one arm in each dispatcher
# at the bottom of this file. setup.sh does not name frameworks: it asks those
# dispatchers whether the choice brings its own models and whether an
# OpenAI-compatible endpoint needs the LiteLLM proxy.

PROJECT_DIR="${PROJECT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
SETUP_DIR="${SETUP_DIR:-$PROJECT_DIR/setup}"
SITES_DIR="${SITES_DIR:-$PROJECT_DIR/sites}"

# A site's directory, from either a name or a path.
#
# The rule is whether the value contains a '/'. With one it is a path to a site
# directory and is used as given; without one it is a name looked up in the sites
# directory shipped with this installation. To use a site directory in the current
# directory, write ./acme — the ./ is what makes it a path.
#
# One concept, not two: a "sites root" is how people organise private sites, and does
# not need to be something the tool resolves.
#
# Names are matched case-insensitively against the directories on disk, so a user or a
# modulefile carrying FRONTIER still finds sites/frontier. Paths are used verbatim,
# because a filesystem path is not ours to fold.
site_dir() {
  local value="${1:-${HPC_SITE:-lumi}}"

  if [[ "$value" == */* ]]; then
    # Absolute, because this value is saved to config.env and read back from
    # wherever the user happens to be next. ./acme resolved to itself, so a later
    # load_config from another directory could not find the site. Fall back to the
    # literal value when it does not exist, so the caller reports the missing
    # directory rather than this function failing silently.
    ( cd "$value" 2>/dev/null && pwd ) || printf '%s' "$value"
    return 0
  fi

  local exact="$SITES_DIR/$value"
  if [[ -d "$exact" ]]; then
    printf '%s' "$exact"
    return 0
  fi

  local lower candidate
  lower="$(printf '%s' "$value" | tr '[:upper:]' '[:lower:]')"
  candidate="$SITES_DIR/$lower"
  if [[ -d "$candidate" ]]; then
    printf '%s' "$candidate"
    return 0
  fi

  # Report the path we looked for rather than succeeding with one that is not there;
  # read_site_config names the missing directory in its error.
  printf '%s' "$exact"
}

# Where this site's skills live. Each site owns every skill it installs, including its
# own copy of one another site also has; there is no shared directory to fall back to.
site_skills_dir() {
  printf '%s/skills' "$(site_dir "$@")"
}

# The MCP bridge must resolve from this file's location, not $PROJECT_DIR, because
# hpc-assistant-init installs into an arbitrary project directory.
HPC_MCP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/hpc-mcp"

CONFIG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/hpc-assistant"
CONFIG_FILE="$CONFIG_DIR/config.env"
CREDENTIALS_FILE="$CONFIG_DIR/credentials.env"
LOG_DIR="$CONFIG_DIR/logs"

DEFAULT_DATA_DIR="$HOME/.local/share/hpc-assistant"
DEFAULT_SIF_DIR="$DEFAULT_DATA_DIR/sif"
# Namespaced by site. Shared, these made a second site silently reuse the first
# site's index: ensure_local_chroma_kb returns early when the data directory is
# non-empty, so a Frontier project would answer LUMI documentation and look fine.
# Resolved late, because the site is not known when this file is sourced.
site_chroma_data_dir() { printf '%s/chroma_data/%s' "$DEFAULT_DATA_DIR" "$(site_slug)"; }
site_docs_dir()        { printf '%s/docs/%s'        "$DEFAULT_DATA_DIR" "$(site_slug)"; }

# Lower-cased site name, safe as a directory component.
site_slug() {
  printf '%s' "${SITE_NAME:-${HPC_SITE:-unknown}}" | tr '[:upper:]' '[:lower:]' | tr -c 'a-z0-9._-' '-'
}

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
# A site is a directory under sites/, holding its own site.conf, the files it ships,
# its modulefile and every skill it installs. setup/site_config.sh reads that file and
# assigns the SITE_* variables below; this function is the thin wrapper that resolves
# a site name or path to a directory first.
#
# Sets: SITE_NAME, SITE_SKILLS, SITE_OPTIONAL_SKILLS,
#       SITE_COLLECTION, SITE_DOCS_*, SITE_KB_BACKEND, SITE_HAS_REMOTE_MCP,
#       SITE_REMOTE_MCP_*, SITE_DEFAULT_INFERENCE, SITE_PARTITION,
#       SITE_SCHEDULER_*, SITE_PERM_*, SITE_LOCAL_*, SITE_DIR_RESOLVED.
#
# SITE_KB_BACKEND is a site pin: a site declares its knowledge base and the user does
# not choose another.
# shellcheck source=setup/site_config.sh
. "$(dirname "${BASH_SOURCE[0]}")/site_config.sh"

get_site_config() {
  local site="${1:-${HPC_SITE:-lumi}}"

  read_site_config "$(site_dir "$site")" || return 1

  # A path-form site is saved to config.env and read back from another directory,
  # so persist what it resolved to rather than what was typed. A name stays a name:
  # it is looked up in SITES_DIR, which does not move.
  if [[ "$site" == */* ]]; then
    HPC_SITE="$SITE_DIR_RESOLVED"
  fi

  if [[ -n "$SITE_KB_BACKEND" ]]; then
    KB_BACKEND="$SITE_KB_BACKEND"
  fi
}

# ── Interactive helpers ────────────────────────────────────────────────────────

read_secret() {
  local prompt="$1" result="" char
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

# Built from the sites/ directory rather than a hardcoded list, so adding a site adds
# its menu entry. This was the second of three places every site had to be named.
select_hpc_site() {
  local names=() name choice index=1

  while IFS= read -r name; do
    names+=( "$name" )
  done < <(list_site_names)

  if [[ ${#names[@]} -eq 0 ]]; then
    echo "ERROR: no sites found in $SITES_DIR" >&2
    exit 1
  fi

  if [[ ${#names[@]} -eq 1 ]]; then
    HPC_SITE="${names[0]}"
    echo "Site: $HPC_SITE (the only one installed)"
    get_site_config "$HPC_SITE"
    return
  fi

  # Which entry Enter should pick. The list is alphabetical, so position 1 means
  # whichever site sorts first — on a LUMI login node that is frontier, and the
  # old hardcoded `choice=1` silently configured the wrong cluster, clone of
  # another site's documentation included. The module already says where we are.
  local default_index="" default_name="${HPC_ASSISTANT_SITE:-}"
  if [[ -n "$default_name" ]]; then
    index=1
    for name in "${names[@]}"; do
      # Names are matched case-insensitively: a modulefile may carry LUMI.
      if [[ "$(printf '%s' "$name" | tr '[:upper:]' '[:lower:]')" \
            == "$(printf '%s' "$default_name" | tr '[:upper:]' '[:lower:]')" ]]; then
        default_index="$index"
        break
      fi
      index=$((index + 1))
    done
  fi

  echo "Select your HPC site:"
  index=1
  for name in "${names[@]}"; do
    if [[ "$index" == "$default_index" ]]; then
      echo "  $index) $name  (this cluster)"
    else
      echo "  $index) $name"
    fi
    index=$((index + 1))
  done

  if [[ -n "$default_index" ]]; then
    read -rp "Choice [$default_index]: " choice
    [[ -z "$choice" ]] && choice="$default_index"
  else
    # No site to infer, so there is no safe default: ask rather than guess.
    read -rp "Choice [1-${#names[@]}]: " choice
    if [[ -z "$choice" ]]; then
      echo "No site selected. Re-run and choose one, or set HPC_ASSISTANT_SITE." >&2
      exit 1
    fi
  fi

  if [[ ! "$choice" =~ ^[0-9]+$ ]] || (( choice < 1 || choice > ${#names[@]} )); then
    echo "Invalid choice." >&2
    exit 1
  fi

  HPC_SITE="${names[$((choice - 1))]}"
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

# What a backend should be offered as, for this site.
#
# Sets INF_API_BASE, INF_MODEL, INF_PROXY_PORT. A site's declared
# defaults.inference.{api_base,model,proxy_port} describe the backend it declares, so
# they apply only when the backend being resolved is that one — LUMI's declared model
# is an Aitta model and must not be offered to someone choosing Anthropic.
#
# The fallbacks are the conventional values for each backend, kept here so there is one
# copy rather than the three that used to be spread across setup.sh and this file.
# The name to show a human. The identifier is what site.conf declares; this is prose.
inference_label() {
  case "${1:-}" in
    anthropic)     printf 'Anthropic API' ;;
    aitta)         printf 'Aitta inference service' ;;
    custom-openai) printf 'Custom OpenAI-compatible endpoint' ;;
    *)             printf '%s' "${1:-unknown}" ;;
  esac
}

inference_defaults() {
  local backend="${1:-}"
  local site_api="" site_model="" site_port=""

  if [[ "$backend" == "${SITE_DEFAULT_INFERENCE:-}" ]]; then
    site_api="${SITE_DEFAULT_API_BASE:-}"
    site_model="${SITE_DEFAULT_MODEL:-}"
    site_port="${SITE_DEFAULT_PROXY_PORT:-}"
  fi

  case "$backend" in
    aitta)
      INF_API_BASE="${site_api:-https://aitta-api.csc.fi/openai/v1}"
      INF_MODEL="${site_model:-Qwen/Qwen3.6-27B}"
      INF_PROXY_PORT="${site_port:-8001}"
      ;;
    anthropic)
      INF_API_BASE="${site_api:-https://api.anthropic.com}"
      INF_MODEL="${site_model:-claude-sonnet-4-6}"
      INF_PROXY_PORT=""
      ;;
    custom-openai)
      INF_API_BASE="${site_api:-$DEFAULT_CUSTOM_API_BASE}"
      INF_MODEL="${site_model:-}"
      INF_PROXY_PORT="${site_port:-8001}"
      ;;
    *)
      # Returning quietly here would let an unrecognised backend reach the end of
      # setup with nothing configured and no error.
      INF_API_BASE=""; INF_MODEL=""; INF_PROXY_PORT=""
      return 1
      ;;
  esac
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
      inference_defaults aitta
      read -rp "Aitta API base URL [$INF_API_BASE]: " INPUT
      AITTA_API_BASE="${INPUT:-$INF_API_BASE}"

      read_secret "Aitta API token: " AITTA_TOKEN

      echo "  (Known models are listed in setup/aitta-proxy/config.yaml)"
      read -rp "Target model [$INF_MODEL]: " INPUT
      TARGET_MODEL="${INPUT:-$INF_MODEL}"

      read -rp "Proxy port [$INF_PROXY_PORT]: " INPUT
      PROXY_PORT="${INPUT:-$INF_PROXY_PORT}"
      ;;
    2)
      INFERENCE_BACKEND="anthropic"
      inference_defaults anthropic
      read_secret "Anthropic API key: " ANTHROPIC_API_KEY
      read -rp "Base URL [$INF_API_BASE]: " INPUT
      ANTHROPIC_BASE_URL="${INPUT:-$INF_API_BASE}"
      read -rp "Model [$INF_MODEL]: " INPUT
      ANTHROPIC_MODEL="${INPUT:-$INF_MODEL}"
      ;;
    3)
      INFERENCE_BACKEND="custom-openai"
      inference_defaults custom-openai || true
      echo ""
      echo "Any endpoint exposing the OpenAI /chat/completions API works here"
      echo "(vLLM, llama.cpp, Ollama, TGI, LiteLLM, a site-hosted gateway, ...)."
      echo "Include the API version path, e.g. http://localhost:8000/v1"
      echo ""
      read -rp "API base URL [$INF_API_BASE]: " INPUT
      CUSTOM_API_BASE="${INPUT:-$INF_API_BASE}"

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

      read -rp "Proxy port [${INF_PROXY_PORT:-8001}]: " INPUT
      PROXY_PORT="${INPUT:-${INF_PROXY_PORT:-8001}}"
      ;;
    *) echo "Invalid choice." >&2; exit 1 ;;
  esac
}

# True when the LiteLLM proxy is required: an OpenAI-compatible backend behind a
# framework that only speaks the Anthropic API. Which frameworks those are is
# framework_needs_litellm_proxy, so a new one is an arm there rather than here.
uses_litellm_proxy() {
  framework_needs_litellm_proxy || return 1
  case "${INFERENCE_BACKEND:-}" in
    aitta|custom-openai) return 0 ;;
    *) return 1 ;;
  esac
}

# True when a local ChromaDB has to be built and served: the knowledge base is one, and
# the framework is connected to it. Which frameworks are is framework_uses_local_chroma.
uses_local_chroma() {
  [[ "${KB_BACKEND:-}" == "local-chroma" ]] || return 1
  framework_uses_local_chroma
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

# Menu order is the wizard order. A new framework is a line here plus one arm in
# each dispatcher at the bottom of this file.
framework_menu_entries() {
  cat <<'EOF'
claude-code|Claude Code
opencode|OpenCode
grok-build|Grok Build
EOF
}

select_agent_framework() {
  local i=0 name label choice

  echo ""
  echo "Select agent framework:"
  while IFS='|' read -r name label; do
    [[ -n "$name" ]] || continue
    i=$((i + 1))
    printf '  %s) %s\n' "$i" "$label"
  done < <(framework_menu_entries)

  read -rp "Choice [1-${i}]: " choice
  if [[ ! "$choice" =~ ^[0-9]+$ ]] || [[ "$choice" -lt 1 || "$choice" -gt "$i" ]]; then
    echo "Invalid choice." >&2
    exit 1
  fi

  i=0
  while IFS='|' read -r name label; do
    [[ -n "$name" ]] || continue
    i=$((i + 1))
    if [[ "$i" -eq "$choice" ]]; then
      AGENT_FRAMEWORK="$name"
      return 0
    fi
  done < <(framework_menu_entries)

  echo "Invalid choice." >&2
  exit 1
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
    fi
    # A remote MCP's name, URL and tool are cluster facts, so nothing about them is
    # saved here: they are re-read from site.conf every run. Cached, a stale copy won —
    # consumers preferred the saved value, so moving the endpoint would leave every
    # existing install injecting the old URL until setup.sh was run again.
    if [[ "$INFERENCE_BACKEND" == "custom-openai" ]]; then
      echo "CUSTOM_API_BASE=${CUSTOM_API_BASE:-}"
      echo "CUSTOM_MODEL=${CUSTOM_MODEL:-}"
    fi
    # Grok Build uses its own models: no proxy, so nothing to remember about one.
    if [[ "$AGENT_FRAMEWORK" != "opencode" && "$AGENT_FRAMEWORK" != "grok-build" ]]; then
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

  # Refuse rather than continue with empty SITE_* variables. A saved HPC_SITE can
  # name a directory that has since moved or been deleted, and every later step
  # would then run against a site that was never read.
  get_site_config "$HPC_SITE" || {
    echo "ERROR: saved site '$HPC_SITE' could not be read ($CONFIG_FILE)." >&2
    return 1
  }

  # Backward-compat: configs written before KB_BACKEND existed are local-chroma.
  KB_BACKEND="${KB_BACKEND:-local-chroma}"
  # Configs written before optional skills existed install none of them.
  ENABLED_OPTIONAL_SKILLS="${ENABLED_OPTIONAL_SKILLS:-}"
}

# ── Agent project configuration (shared by setup.sh and hpc-assistant-init) ───

# prepare_system_prompt_vars built a {{KB_INSTRUCTION}} sentence for the shared prompt
# template. Both are gone: each site writes that sentence itself, naming its own
# knowledge base, which is the only way a site with none can say so in its own words.

copy_site_system_prompt() {
  local dest="$1"

  # Always the site's own file. --render is about the agent configuration, where a
  # user may want the endpoint and model they asked for rather than baked-in ones;
  # rendering a prompt from a shared template would substitute a cluster name into
  # generic filesystem advice, which is worse, not more configurable.
  cp "$SITE_DIR_RESOLVED/$SITE_FILE_SYSTEM_PROMPT" "$dest"
}

# From the site, not a case statement: this was the fourth place every site's skills
# had to be named.
optional_skill_description() {
  local want="$1" line
  while IFS= read -r line; do
    [[ "${line%%	*}" == "$want" ]] || continue
    printf '%s' "${line#*	}"
    return 0
  done <<< "${SITE_OPTIONAL_SKILL_DESCRIPTIONS:-}"
  printf 'optional skill'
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

# The copy is made in a directory of its own beside the destination and swapped in.
# Whatever was there is moved aside, not deleted, until the swap and $3 have both
# succeeded; if either fails it is put back. $3, when given, is run once the copy is in
# place.
_copy_skill() {
  local dest_root="$1" skill="$2" after_copy="${3:-}"
  local src dest="$1/$2" stage old=""
  src="$(site_skills_dir)/$skill"
  if [[ ! -d "$src" ]]; then
    echo "  WARNING: Skill directory not found: $src" >&2
    return 0
  fi
  echo "  Installing skill: $skill"
  stage="$(mktemp -d "$dest_root/.$skill.XXXXXX")" || return 1
  if ! cp -r "$src" "$stage/new"; then
    rm -rf "$stage"
    return 1
  fi
  if [[ -e "$dest" || -L "$dest" ]]; then
    old="$stage/old"
    if ! mv "$dest" "$old"; then
      rm -rf "$stage"
      return 1
    fi
  fi
  if mv "$stage/new" "$dest" && { [[ -z "$after_copy" ]] || "$after_copy" "$dest_root" "$skill"; }; then
    rm -rf "$stage"
    return 0
  fi
  # Init's copy leaves the skill's path before what was there comes back. If either move
  # fails, the stage stays, since it may hold the only copy of the user's directory.
  if [[ -e "$dest" || -L "$dest" ]] && ! mv "$dest" "$stage/failed"; then
    echo "  ERROR: could not take the failed copy of $skill out of $dest${old:+; the original is in $old}" >&2
    return 1
  fi
  if [[ -n "$old" ]] && ! mv "$old" "$dest"; then
    echo "  ERROR: could not put $dest back; it is in $old" >&2
    return 1
  fi
  rm -rf "$stage"
  return 1
}

# $2, when given, is a command run with the destination and each skill's name once that
# skill is in place, and only then.
install_site_skills() {
  local dest_root="$1" after_copy="${2:-}"
  mkdir -p "$dest_root"

  local skill
  for skill in $SITE_SKILLS; do
    _copy_skill "$dest_root" "$skill" "$after_copy" || return 1
  done

  for skill in ${SITE_OPTIONAL_SKILLS:-}; do
    if is_optional_skill_enabled "$skill"; then
      _copy_skill "$dest_root" "$skill" "$after_copy" || return 1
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

# Fall back to what the site declares, not to one cluster's values. These used to be
# "lumi" and "small-g" literally, so any other site's project was configured with
# LUMI's host alias and a partition that does not exist there — and "small-g" is not
# caught by grepping for "lumi".
local_mode_defaults() {
  LOCAL_ROOT="${LOCAL_ROOT:-$PWD}"
  REMOTE_HOST="${REMOTE_HOST:-${SITE_LOCAL_REMOTE_HOST:-}}"
  REMOTE_ROOT="${REMOTE_ROOT:-}"
  SLURM_ACCOUNT="${SLURM_ACCOUNT:-}"
  FILE_ACCESS_MODE="${FILE_ACCESS_MODE:-rsync}"
  SSHFS_MOUNTPOINT="${SSHFS_MOUNTPOINT:-$HOME/mnt/${REMOTE_HOST:-cluster}}"
  DEFAULT_PARTITION="${DEFAULT_PARTITION:-${SITE_PARTITION:-}}"

  # A site that declares neither cannot be reached, and saying so here beats writing a
  # configuration that points at the wrong machine.
  if [[ -z "$REMOTE_HOST" ]]; then
    echo "ERROR: no SSH host alias. Pass --remote-host, or have the site declare" >&2
    echo "       local_mode.remote_host in its site.conf." >&2
    return 1
  fi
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

# A whitespace-separated list as a JSON array. No jq on a login node, and no Python
# either, so this is the shell doing it: each word quoted, comma separated.
# One JSON array from a newline-separated list.
#
# `for item in $1` split every value on whitespace and glob-expanded it against the
# working directory, so `scontrol show *` — which site.conf's own format note offers
# as the reason repeated keys exist — became three elements, one of them whatever
# happened to be in the current directory. Values are read a line at a time now, and
# escaped for JSON: a literal " or \ in a path would otherwise produce a file the
# bridge cannot parse.
_json_array() {
  local out="" item
  while IFS= read -r item; do
    [[ -n "$item" ]] || continue
    item="${item//\\/\\\\}"
    item="${item//\"/\\\"}"
    out="${out:+$out, }\"$item\""
  done <<< "${1:-}"
  printf '[%s]' "$out"
}

# NAME<tab>value lines to a JSON object, as site_config.sh flattens preamble.env.*.
# Name and value are escaped separately; a line without a tab is skipped rather than
# written as a key with no value, which the bridge would reject at load.
_json_object() {
  local out="" line name value
  while IFS= read -r line; do
    [[ -n "$line" ]] || continue
    case "$line" in *"	"*) ;; *) continue ;; esac
    name="${line%%	*}"
    value="${line#*	}"
    name="${name//\\/\\\\}"; name="${name//\"/\\\"}"
    value="${value//\\/\\\\}"; value="${value//\"/\\\"}"
    out="${out:+$out, }\"$name\": \"$value\""
  done <<< "${1:-}"
  printf '{%s}' "$out"
}

# Escape a scalar for use inside a JSON string. _json_array and _json_object do this
# for their elements; a value substituted straight into a quoted field in a template
# needs it too, or a path holding a \ or a " produces a file the bridge cannot parse.
# Templates that are not JSON -- sync-to-remote.sh, local-mode-prompt.md -- must not
# use this: a backslash is literal there.
_json_scalar() {
  local text="$1"
  text="${text//\\/\\\\}"
  text="${text//\"/\\\"}"
  printf '%s' "$text"
}

# Escape a string for use as sed's replacement text, where \, & and the delimiter
# are special. Without this a path containing & silently re-inserted the matched
# placeholder, and one containing | aborted the render with a sed syntax error.
# Applied last, after any JSON escaping: it has to see the bytes that will be written.
_sed_replacement() {
  local text="$1"
  text="${text//\\/\\\\}"
  text="${text//&/\\&}"
  text="${text//|/\\|}"
  printf '%s' "$text"
}

render_hpc_assistant_config() {
  local dest="$1"

  # Everything site-specific used to be literal LUMI data inside this parameterized
  # template, so every project got LUMI's readable paths and LUMI's login commands
  # whatever site was asked for.
  local readable_paths login_commands env_probes scheduler_commands preamble_modules
  local preamble_env preamble_commands
  readable_paths="$(_sed_replacement "$(_json_array "${SITE_LOCAL_READABLE_PATHS:-}")")"
  login_commands="$(_sed_replacement "$(_json_array "${SITE_LOCAL_LOGIN_COMMANDS:-}")")"
  env_probes="$(_sed_replacement "$(_json_array "${SITE_LOCAL_ENV_PROBES:-}")")"
  scheduler_commands="$(_sed_replacement "$(_json_array "${SITE_SCHEDULER_COMMANDS:-}")")"
  preamble_modules="$(_sed_replacement "$(_json_array "${SITE_PREAMBLE_MODULES:-}")")"
  preamble_env="$(_sed_replacement "$(_json_object "${SITE_PREAMBLE_ENV:-}")")"
  preamble_commands="$(_sed_replacement "$(_json_array "${SITE_PREAMBLE_COMMANDS:-}")")"

  sed \
    -e "s|{{HPC_SITE}}|$(_sed_replacement "$(_json_scalar "${SITE_DISPLAY_NAME}")")|g" \
    -e "s|{{READABLE_PATHS}}|${readable_paths}|g" \
    -e "s|{{LOGIN_COMMANDS}}|${login_commands}|g" \
    -e "s|{{ENV_PROBES}}|${env_probes}|g" \
    -e "s|{{SCHEDULER_BACKEND}}|${SITE_SCHEDULER_BACKEND:-slurm}|g" \
    -e "s|{{SCHEDULER_COMMANDS}}|${scheduler_commands}|g" \
    -e "s|{{TRANSPORT}}|${SITE_LOCAL_TRANSPORT:-ssh}|g" \
    -e "s|{{PREAMBLE_MODULES}}|${preamble_modules}|g" \
    -e "s|{{PREAMBLE_ENV}}|${preamble_env}|g" \
    -e "s|{{PREAMBLE_COMMANDS}}|${preamble_commands}|g" \
    -e "s|{{PREAMBLE_APPLY_TO_SCHEDULER}}|${SITE_PREAMBLE_APPLY_TO_SCHEDULER:-false}|g" \
    -e "s|{{REMOTE_HOST}}|$(_sed_replacement "$(_json_scalar "${REMOTE_HOST}")")|g" \
    -e "s|{{REMOTE_ROOT}}|$(_sed_replacement "$(_json_scalar "${REMOTE_ROOT}")")|g" \
    -e "s|{{SLURM_ACCOUNT}}|$(_sed_replacement "$(_json_scalar "${SLURM_ACCOUNT}")")|g" \
    -e "s|{{DEFAULT_PARTITION}}|$(_sed_replacement "$(_json_scalar "${DEFAULT_PARTITION}")")|g" \
    -e "s|{{GPUS_PER_NODE}}|$(_sed_replacement "$(_json_scalar "${SITE_GPUS_PER_NODE:-1}")")|g" \
    -e "s|{{FILE_ACCESS_MODE}}|$(_sed_replacement "$(_json_scalar "${FILE_ACCESS_MODE}")")|g" \
    -e "s|{{LOCAL_ROOT}}|$(_sed_replacement "$(_json_scalar "${LOCAL_ROOT}")")|g" \
    -e "s|{{SSHFS_MOUNTPOINT}}|$(_sed_replacement "$(_json_scalar "${SSHFS_MOUNTPOINT}")")|g" \
    "$SETUP_DIR/templates/hpc-assistant-local.json" > "$dest"
}

# Nothing in hpc-mcp moves files, so the project needs a transfer command of its own.
# Rendered rather than documented because the exclude list is the only thing standing
# between a routine push and overwriting job output on the cluster.
render_sync_script() {
  local dest="$1"
  sed \
    -e "s|{{REMOTE_HOST}}|$(_sed_replacement "${REMOTE_HOST}")|g" \
    -e "s|{{REMOTE_ROOT}}|$(_sed_replacement "${REMOTE_ROOT}")|g" \
    "$SETUP_DIR/templates/sync-to-remote.sh" > "$dest"
  chmod +x "$dest"
}

# The site prompt describes working on the cluster; local mode changes where work
# belongs. Appending keeps one source of truth for the shared HPC safety rules.
# The template marks a few passages <!-- only:grok-build --> or <!-- not:grok-build -->,
# where Grok Build enforces less than the OpenCode and Claude Code overlays. The other
# framework's passage is dropped, and the marker lines with it.
append_local_mode_prompt() {
  local dest="$1" drop="only" keep="not"
  if [[ "${AGENT_FRAMEWORK:-opencode}" == "grok-build" ]]; then
    drop="not" keep="only"
  fi
  sed \
    -e "/^<!-- ${drop}:grok-build -->\$/,/^<!-- \/${drop}:grok-build -->\$/d" \
    -e "/^<!-- \/\{0,1\}${keep}:grok-build -->\$/d" \
    -e "s|{{REMOTE_HOST}}|$(_sed_replacement "${REMOTE_HOST}")|g" \
    -e "s|{{REMOTE_ROOT}}|$(_sed_replacement "${REMOTE_ROOT}")|g" \
    "$SETUP_DIR/templates/local-mode-prompt.md" >> "$dest"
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
  local project_dir="$1" framework="${2:-opencode}"
  local HPC_MCP_ARGV=()

  # A sandboxed agent cannot start the bridge: it runs outside the sandbox and is
  # registered by URL, with the token read from the project.
  if [[ "${SANDBOX_MODE:-false}" != "true" ]]; then
    resolve_hpc_mcp_command "$project_dir"
  fi

  case "$framework" in
    opencode)    register_opencode_hpc_mcp "$project_dir" "${HPC_MCP_ARGV[@]}" ;;
    claude-code) register_claude_hpc_mcp "$project_dir" "${HPC_MCP_ARGV[@]}" ;;
    grok-build)  register_grok_build_hpc_mcp "$project_dir" "${HPC_MCP_ARGV[@]}" ;;
    *)
      echo "  ERROR: no hpc-mcp registration for framework: $framework" >&2
      return 1
      ;;
  esac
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
  prompt_file="$(framework_prompt_file "$project_dir")" || return 1

  if grep -q '^## Local Mode$' "$prompt_file" 2>/dev/null; then
    echo "  Skipping local-mode section in $(basename "$prompt_file") (already present)"
  else
    append_local_mode_prompt "$prompt_file"
    echo "  Appended local-mode section to $(basename "$prompt_file")"
  fi

  framework_apply_local "$project_dir"

  if register_hpc_mcp_server "$project_dir" "${AGENT_FRAMEWORK:-opencode}"; then
    framework_registered_bridge
  else
    echo "  ERROR: the hpc-mcp bridge was not registered; see the error above." >&2
    return 1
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
      id="$(python3 -I -c 'import hashlib, sys; print(hashlib.sha256(sys.argv[1].encode()).hexdigest()[:8])' \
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
  python3 -I - "$1" <<'PYEOF'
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
  HPC_SETUP_DIR="$SETUP_DIR" python3 -I - "$project_dir/opencode.json" <<'PYEOF'
import json, os, sys
sys.path.append(os.environ["HPC_SETUP_DIR"])
import hpc_json_file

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
    hpc_json_file.write(path, config)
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
  python3 -I - "$dest" "$SANDBOX_MCP_PORT" "$MICROSANDBOX_MCP_HOST" <<'PYEOF'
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
    (umask 077 && python3 -I -c 'import secrets; print(secrets.token_urlsafe(32))' >"$state_dir/mcp-token")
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
  HPC_SITE="${HPC_SITE:-lumi}"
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
  CHROMA_DATA_DIR="${CHROMA_DATA_DIR:-$(site_chroma_data_dir)}"
  DOCS_DIR="${DOCS_DIR:-$(site_docs_dir)}"
  export BUILD_DB_SIF CHROMA_MCP_SIF CHROMA_DATA_DIR DOCS_DIR CONTAINER_RT

  if [[ ! -f "$BUILD_DB_SIF" || ! -f "$CHROMA_MCP_SIF" ]]; then
    echo "ERROR: local Chroma images not found." >&2
    echo "  build-db   : $BUILD_DB_SIF" >&2
    echo "  chroma-mcp : $CHROMA_MCP_SIF" >&2
    echo "Pull them once, then re-run init from the project directory (${PROJECT_TARGET:-your project}):" >&2
    echo "  mkdir -p \"$DEFAULT_SIF_DIR\"" >&2
    echo "  $CONTAINER_RT build \"$DEFAULT_SIF_DIR/build-db.sif\" docker://docker.io/amdenterpriseai/hpc-assistant:build-db-latest" >&2
    echo "  $CONTAINER_RT build \"$DEFAULT_SIF_DIR/chroma-mcp.sif\" docker://docker.io/amdenterpriseai/hpc-assistant:chroma-mcp-latest" >&2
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

# Every remote-MCP name any installed site declares. Teardown needs the whole set
# rather than the current site's, because the registration it is removing may have been
# made while a different site was selected.
all_site_remote_mcp_names() {
  local dir name
  for dir in "$SITES_DIR"/*/; do
    [[ -f "$dir/site.conf" ]] || continue
    name="$(sed -n 's/^[[:space:]]*knowledge_base\.name[[:space:]]*=[[:space:]]*//p' "$dir/site.conf" | head -1)"
    [[ -n "$name" ]] && printf '%s\n' "$name"
  done
}

# Framework implementations. Sourced last so they can call the helpers above.
# shellcheck source=frameworks/opencode.sh
source "$SETUP_DIR/frameworks/opencode.sh"
# shellcheck source=frameworks/claude-code.sh
source "$SETUP_DIR/frameworks/claude-code.sh"
# shellcheck source=frameworks/grok-build.sh
source "$SETUP_DIR/frameworks/grok-build.sh"

# Where local mode appends the "Local Mode" section of the system prompt.
framework_prompt_file() {
  local project_dir="$1"
  case "${AGENT_FRAMEWORK:-opencode}" in
    claude-code) printf '%s\n' "$project_dir/CLAUDE.md" ;;
    opencode|grok-build) printf '%s\n' "$project_dir/AGENTS.md" ;;
    *)
      echo "ERROR: no system prompt file for framework: ${AGENT_FRAMEWORK:-}" >&2
      return 1
      ;;
  esac
}

# Permission overlay or guard. The shared local-mode files are written by the caller.
framework_apply_local() {
  local project_dir="$1"
  case "${AGENT_FRAMEWORK:-opencode}" in
    opencode)
      apply_local_permission_overlay "$project_dir/opencode.json" "$FILE_ACCESS_MODE"
      echo "  Applied local-mode permission overlay to opencode.json"
      ;;
    claude-code)
      apply_local_claude_permission_overlay "$project_dir/.claude/settings.json"
      echo "  Applied local-mode permission overlay to .claude/settings.json"
      ;;
    grok-build)
      install_cursor_guard "$project_dir"
      echo "  Installed the Grok Build guard: .cursor/hooks.json, .cursor/hooks/hpc-guard.py, .cursor/sandbox.json, .cursor/permissions.json"
      ;;
    *)
      echo "ERROR: no local-mode setup for framework: ${AGENT_FRAMEWORK:-}" >&2
      return 1
      ;;
  esac
}

framework_registered_bridge() {
  case "${AGENT_FRAMEWORK:-opencode}" in
    claude-code) echo "  Registered the hpc-mcp bridge in .mcp.json" ;;
    grok-build)  echo "  Registered the hpc-mcp bridge in .cursor/mcp.json" ;;
    opencode)    echo "  Registered the hpc-mcp bridge in opencode.json" ;;
    *)
      echo "ERROR: no hpc-mcp registration message for framework: ${AGENT_FRAMEWORK:-}" >&2
      return 1
      ;;
  esac
}

# $2 is "announce" when the wizard wants its one-line preamble. init omits it.
configure_agent_project() {
  local project_dir="$1"
  case "${AGENT_FRAMEWORK:-opencode}" in
    opencode)
      if [[ "${2:-}" == "announce" ]]; then
        echo "Setting up OpenCode skills, rules, and MCP..."
      fi
      configure_opencode_project "$project_dir"
      ;;
    claude-code)
      if [[ "${2:-}" == "announce" ]]; then
        echo "Setting up Claude Code skills and MCP..."
      fi
      configure_claude_code_project "$project_dir"
      ;;
    grok-build)
      if [[ "${2:-}" == "announce" ]]; then
        echo "Setting up Grok Build skills and MCP..."
      fi
      configure_grok_build_project "$project_dir"
      ;;
    *)
      echo "ERROR: unsupported agent framework: ${AGENT_FRAMEWORK:-}" >&2
      echo "       Expected: claude-code, opencode or grok-build." >&2
      echo "       A saved choice lives in \$XDG_CONFIG_HOME/hpc-assistant/config.env." >&2
      return 1
      ;;
  esac
}

launch_agent() {
  case "${AGENT_FRAMEWORK:-}" in
    claude-code) launch_claude_code ;;
    opencode)    launch_opencode ;;
    grok-build)  launch_grok_build ;;
    *)
      # Reachable only from a saved config.env written by an older version.
      echo "ERROR: unsupported agent framework: $AGENT_FRAMEWORK" >&2
      echo "       Expected: claude-code, opencode or grok-build." >&2
      echo "       Re-run setup/setup.sh to choose one." >&2
      return 1
      ;;
  esac
}

# True when the person is not asked which inference service to use.
framework_brings_own_models() {
  case "${AGENT_FRAMEWORK:-opencode}" in
    grok-build) return 0 ;;
    opencode|claude-code) return 1 ;;
    *)
      echo "ERROR: unsupported agent framework: ${AGENT_FRAMEWORK:-}" >&2
      return 1
      ;;
  esac
}

# Records INFERENCE_BACKEND=none when this framework brings its own models: there is
# no backend, and the framework's name is already in AGENT_FRAMEWORK.
# Returns 0 if the caller should skip the inference questions.
framework_assign_own_inference() {
  framework_brings_own_models || return 1
  INFERENCE_BACKEND="none"
  export INFERENCE_BACKEND
}

# True when this framework speaks only the Anthropic API, so an
# OpenAI-compatible endpoint has to go through the LiteLLM proxy. A framework
# that brings its own models never does.
framework_needs_litellm_proxy() {
  if framework_brings_own_models; then
    return 1
  fi
  case "${AGENT_FRAMEWORK:-opencode}" in
    claude-code) return 0 ;;
    opencode) return 1 ;;
    *)
      echo "ERROR: unsupported agent framework: ${AGENT_FRAMEWORK:-}" >&2
      return 1
      ;;
  esac
}

# True when this framework is connected to a local ChromaDB knowledge base. Grok Build
# is not, so for it nothing is cloned, built or started.
framework_uses_local_chroma() {
  case "${AGENT_FRAMEWORK:-opencode}" in
    opencode|claude-code) return 0 ;;
    grok-build) return 1 ;;
    *)
      echo "ERROR: unsupported agent framework: ${AGENT_FRAMEWORK:-}" >&2
      return 1
      ;;
  esac
}

# One line for the defaults screen and the summary, when the framework brings
# its own models.
framework_inference_summary() {
  case "${AGENT_FRAMEWORK:-opencode}" in
    grok-build) grok_build_inference_summary ;;
    *)
      echo "ERROR: no inference summary for framework: ${AGENT_FRAMEWORK:-}" >&2
      return 1
      ;;
  esac
}

# What a summary or banner says is answering: the backend, or, for a framework that
# brings its own models, what it uses instead of one.
inference_summary() {
  if framework_brings_own_models; then
    framework_inference_summary
  else
    printf '%s\n' "${INFERENCE_BACKEND:-}"
  fi
}

# Said when an OpenAI-compatible endpoint was chosen and this framework does
# not need the proxy. Silent unless that framework has something to say.
framework_proxy_unused_note() {
  case "${AGENT_FRAMEWORK:-opencode}" in
    opencode) opencode_proxy_unused_note ;;
    *) ;;
  esac
}

# Grok Build refuses inference flags. The others accept them.
framework_check_options() {
  case "${AGENT_FRAMEWORK:-opencode}" in
    opencode|claude-code) ;;
    grok-build) grok_build_check_options || return 1 ;;
    *)
      echo "ERROR: Unsupported framework: $AGENT_FRAMEWORK" >&2
      echo "       Expected: opencode, claude-code, or grok-build" >&2
      return 1
      ;;
  esac
}

# The LiteLLM warning, for the framework that needs the proxy.
framework_warn() {
  case "${AGENT_FRAMEWORK:-opencode}" in
    claude-code) warn_claude_code ;;
    opencode|grok-build) ;;
    *) ;;
  esac
}

# $1 is "init" or "setup". $2 is the project directory (init).
framework_next_steps() {
  local context="${1:-init}" project_dir="${2:-}"
  case "${AGENT_FRAMEWORK:-opencode}" in
    opencode)    opencode_next_steps "$context" "$project_dir" ;;
    claude-code) claude_code_next_steps "$context" "$project_dir" ;;
    grok-build)  grok_build_next_steps "$context" "$project_dir" ;;
    *)
      echo "ERROR: no next steps for framework: ${AGENT_FRAMEWORK:-}" >&2
      return 1
      ;;
  esac
}
