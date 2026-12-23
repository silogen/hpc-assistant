# Copyright Advanced Micro Devices, Inc.
#
# SPDX-License-Identifier: MIT
#
# OpenCode: project setup, local-mode permissions, the hpc bridge, launch and teardown.
# Sourced by config.sh — do not execute directly.

render_opencode_json() {
  local dest="$1"
  # A custom endpoint has no pre-baked site template by definition — its URL and
  # model come from the user, so always render from the parameterized template.
  # A site's own file when it ships one for this backend, otherwise the template.
  # Was a test for HPC_SITE == "LUMI"; see copy_site_system_prompt for why that is the
  # wrong question.
  # The site names its own finished files. These were hardcoded, so file.opencode.*
  # in site.conf was accepted and ignored.
  #
  # custom-openai is deliberately absent: the endpoint and model come from the user,
  # so a shipped file would silently override --api-base and --model. Wiring the key
  # added that arm and contradicted the note above.
  local shipped=""
  case "${INFERENCE_BACKEND:-aitta}" in
    aitta)     shipped="$SITE_FILE_OPENCODE_AITTA" ;;
    anthropic) shipped="$SITE_FILE_OPENCODE_ANTHROPIC" ;;
  esac
  if [[ -n "$shipped" && "${USE_SITE_FILES:-true}" == "true" ]] \
     && [[ -f "$SITE_DIR_RESOLVED/$shipped" ]]; then
    cp "$SITE_DIR_RESOLVED/$shipped" "$dest"
    return 0
  fi

  AITTA_API_BASE="${AITTA_API_BASE:-https://aitta-api.csc.fi/openai/v1}"
  TARGET_MODEL="${TARGET_MODEL:-Qwen/Qwen3.6-27B}"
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

  # Every value below goes through _sed_replacement. An & in sed's replacement text
  # means "whatever matched", so an API base carrying a query string -- the ordinary
  # shape of a gateway URL -- used to re-insert its own placeholder, and a | aborted
  # the render outright.
  oc_mcp_block="$(_sed_replacement "$oc_mcp_block")"

  case "${INFERENCE_BACKEND:-aitta}" in
    aitta)
      sed \
        -e "s|{{AITTA_API_BASE}}|$(_sed_replacement "$(_json_scalar "${AITTA_API_BASE}")")|g" \
        -e "s|{{TARGET_MODEL}}|$(_sed_replacement "$(_json_scalar "${TARGET_MODEL}")")|g" \
        -e "s|\"{{OC_MCP_BLOCK}}\"|${oc_mcp_block}|g" \
        "$SETUP_DIR/templates/opencode-aitta.json" > "$dest"
      ;;
    anthropic)
      sed \
        -e "s|{{ANTHROPIC_MODEL}}|$(_sed_replacement "$(_json_scalar "${ANTHROPIC_MODEL}")")|g" \
        -e "s|\"{{OC_MCP_BLOCK}}\"|${oc_mcp_block}|g" \
        "$SETUP_DIR/templates/opencode-anthropic.json" > "$dest"
      ;;
    custom-openai)
      resolve_openai_endpoint || return 1
      sed \
        -e "s|{{CUSTOM_API_BASE}}|$(_sed_replacement "$(_json_scalar "${ENDPOINT_API_BASE}")")|g" \
        -e "s|{{CUSTOM_MODEL}}|$(_sed_replacement "$(_json_scalar "${ENDPOINT_MODEL}")")|g" \
        -e "s|\"{{OC_MCP_BLOCK}}\"|${oc_mcp_block}|g" \
        "$SETUP_DIR/templates/opencode-custom.json" > "$dest"
      ;;
    *)
      echo "ERROR: Unknown inference backend: ${INFERENCE_BACKEND}" >&2
      return 1
      ;;
  esac
}

configure_opencode_project() {
  local project_dir="$1"
  local oc_skills_dir="$project_dir/.opencode/skills"

  echo "Configuring OpenCode in: $project_dir"
  install_site_skills "$oc_skills_dir"

  if _should_write_file "$project_dir/AGENTS.md"; then
    copy_site_system_prompt "$project_dir/AGENTS.md"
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

  HPC_SETUP_DIR="$SETUP_DIR" python3 -I - "$oc_config" "$file_access_mode" <<'PYEOF'
import json, os, sys
sys.path.append(os.environ["HPC_SETUP_DIR"])
import hpc_json_file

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
# globs match `ls /elsewhere`, and a bash allow is what actually ran after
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

hpc_json_file.write(path, cfg)
PYEOF
}

# The hpc bridge in opencode.json. Called by register_hpc_mcp_server, which has
# already built the command in the arguments after the project directory.
register_opencode_hpc_mcp() {
  local project_dir="$1" target="$1/opencode.json"
  shift

  if [[ ! -f "$target" ]]; then
    echo "  ERROR: opencode.json not found at $target" >&2
    return 1
  fi

  # Sandbox mode registers a remote URL: the bridge runs on the host, and the
  # token is read from the project. The caller does not build a command in that case.
  HPC_SETUP_DIR="$SETUP_DIR" python3 -I - "$target" "${SANDBOX_MODE:-false}" "$SANDBOX_MCP_PORT" \
    "$(sandbox_mcp_url_host)" "$@" <<'PYEOF'
import json, os, sys
sys.path.append(os.environ["HPC_SETUP_DIR"])
import hpc_json_file

path, sandbox, port, mcp_host = sys.argv[1:5]
argv = sys.argv[5:]

config = {}
if os.path.exists(path):
    with open(path) as handle:
        config = json.load(handle)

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

hpc_json_file.write(path, config)
PYEOF
}

launch_opencode() {
  echo "Launching OpenCode..."
  echo "  Working directory: $PROJECT_DIR"
  echo ""

  cd "$PROJECT_DIR"
  # Background subagents require OpenCode >= 1.14.51. On older versions the flag
  # is silently ignored and such jobs block the primary session.
  OC_VERSION=$(opencode --version 2>/dev/null | grep -oP '\d+\.\d+\.\d+' | head -1 || echo "unknown")
  echo "  OpenCode version: $OC_VERSION"
  echo "  NOTE: background subagents (non-blocking monitor) require OpenCode >= 1.14.51."
  echo "        On older versions such job blocks the primary session until the job completes."

  case "$INFERENCE_BACKEND" in
    aitta)
      exec env \
        AITTA_TOKEN="${AITTA_TOKEN}" \
        OPENCODE_EXPERIMENTAL_BACKGROUND_SUBAGENTS=true \
        opencode
      ;;
    custom-openai)
      # Base URL and model live in opencode.json; only the key is injected here.
      exec env \
        CUSTOM_API_KEY="${CUSTOM_API_KEY:-$PLACEHOLDER_API_KEY}" \
        OPENCODE_EXPERIMENTAL_BACKGROUND_SUBAGENTS=true \
        opencode
      ;;
    anthropic)
      exec env \
        ANTHROPIC_API_KEY="${ANTHROPIC_API_KEY}" \
        OPENCODE_EXPERIMENTAL_BACKGROUND_SUBAGENTS=true \
        opencode
      ;;
  esac
}

# Teardown removes every framework's generated files, not only the selected one.
# AGENTS.md is also what Grok Build writes, so dropping it here removes both.
remove_opencode_project() {
  local project_dir="$1"

  if [[ -d "$project_dir/.opencode/skills" ]]; then
    rm -rf "$project_dir/.opencode/skills"
    echo "  Removed $project_dir/.opencode/skills/"
    rmdir "$project_dir/.opencode" 2>/dev/null && echo "  Removed empty $project_dir/.opencode/" || true
  fi

  if [[ -f "$project_dir/AGENTS.md" ]]; then
    rm -f "$project_dir/AGENTS.md"
    echo "  Removed $project_dir/AGENTS.md"
  fi

  if [[ -f "$project_dir/opencode.json" ]]; then
    rm -f "$project_dir/opencode.json"
    echo "  Removed $project_dir/opencode.json"
  fi
}

# Said when an OpenAI-compatible endpoint was chosen: OpenCode speaks that API,
# so the LiteLLM proxy is not started.
opencode_proxy_unused_note() {
  echo "  OpenCode talks OpenAI API natively — aitta-proxy not needed."
}

# $1 is "init" (hpc-assistant-init) or "setup" (the wizard). $2 is the project
# directory, used by init.
opencode_next_steps() {
  local context="$1" project_dir="${2:-}"
  case "$context" in
    init)
      if [[ "$INFERENCE_BACKEND" == "aitta" ]]; then
        echo "  export AITTA_TOKEN=<your-token>"
        echo "  opencode    # or: bash $SETUP_DIR/launch.sh (after saving credentials via setup.sh)"
      elif [[ "$INFERENCE_BACKEND" == "custom-openai" ]]; then
        echo "  export CUSTOM_API_KEY=<your-key>   # skip if your endpoint ignores it"
        echo "  opencode    # endpoint + model are baked into opencode.json"
      else
        echo "  export ANTHROPIC_API_KEY=<your-key>"
        echo "  opencode"
      fi
      ;;
    setup)
      echo "To launch the assistant:"
      echo "  bash $SETUP_DIR/launch.sh"
      echo ""
      echo "Or use OpenCode directly from the project directory:"
      echo "  cd $PROJECT_DIR && opencode"
      ;;
  esac
}
