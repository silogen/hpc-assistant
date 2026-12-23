# Copyright Advanced Micro Devices, Inc.
#
# SPDX-License-Identifier: MIT
#
# Grok Build: project setup, the local-mode guard, the hpc bridge, launch and teardown.
# Sourced by config.sh — do not execute directly.

# Grok Build reads AGENTS.md and project skills (.cursor/skills) itself. The editor takes
# a project's MCP servers from .cursor/mcp.json, not from opencode.json or Claude Code's
# .mcp.json, though the grok terminal app reads .mcp.json too. The local-mode guard
# (install_cursor_guard) is the one part that bounds what the agent may do.
configure_grok_build_project() {
  local project_dir="$1"

  echo "Configuring Grok Build in: $project_dir"
  install_cursor_skills "$project_dir" || return 1

  if _should_write_file "$project_dir/AGENTS.md"; then
    copy_site_system_prompt "$project_dir/AGENTS.md"
    echo "  Wrote AGENTS.md"
  else
    echo "  Skipping AGENTS.md (already exists; use --force to overwrite)"
  fi

  # A site with no knowledge base registers nothing. local-chroma needs a container
  # runtime and a running instance, which this minimal integration does not manage, so
  # framework_uses_local_chroma keeps it from being built or started at all.
  case "${KB_BACKEND:-}" in
    remote-mcp)
      put_cursor_mcp_server "$project_dir/.cursor/mcp.json" "$SITE_REMOTE_MCP_NAME" \
        "{\"url\": \"${SITE_REMOTE_MCP_URL}\"}" || return 1
      record_cursor_install "$project_dir" mcpServers "$SITE_REMOTE_MCP_NAME" || return 1
      echo "  Registered the $SITE_REMOTE_MCP_NAME MCP in .cursor/mcp.json"
      ;;
    local-chroma)
      echo "  NOTE: Grok Build is not connected to the local ChromaDB knowledge base; it is" \
        "neither built nor started for it." >&2
      ;;
  esac
}

# Adds or replaces one entry under mcpServers, keeping whatever else the file holds.
# Shell and awk, not Python: this runs from hpc-assistant-init on a login node.
put_cursor_mcp_server() {
  local dest="$1" name="$2" entry="$3"
  mkdir -p "$(dirname "$dest")"
  CURSOR_JSON_ENTRY="$entry" awk -f "$SETUP_DIR/frameworks/cursor-json.awk" \
    -v op=mcp_put -v name="$name" -- "$dest"
}

# What init put into .cursor/, so that teardown removes that and nothing else. Teardown
# runs for every framework, and .cursor/ is often the user's own: a sandbox.json they
# wrote can hold the very values init sets, and a skill or server of theirs can share a
# name with one of ours, so the files alone cannot say whose anything is.
CURSOR_INSTALL_RECORD=".cursor/hpc-assistant-install.json"

# $3 is the names to add to list $2, one per line.
record_cursor_install() {
  local project_dir="$1" list="$2" names="$3"
  [[ -n "${names//[[:space:]]/}" ]] || return 0
  CURSOR_JSON_NAMES="$names" awk -f "$SETUP_DIR/frameworks/cursor-json.awk" \
    -v op=record_add -v name="$list" -- "$project_dir/$CURSOR_INSTALL_RECORD"
}

read_cursor_install() {
  awk -f "$SETUP_DIR/frameworks/cursor-json.awk" -v op=record_list -v name="$2" \
    -- "$1/$CURSOR_INSTALL_RECORD"
}

# Called by _copy_skill after it has installed the copy. If recording fails,
# _copy_skill rolls back the swap.
record_cursor_skill() {
  record_cursor_install "$(dirname "$(dirname "$1")")" skills "$2"
}

forget_cursor_skill() {
  CURSOR_JSON_NAMES="$2" awk -f "$SETUP_DIR/frameworks/cursor-json.awk" \
    -v op=record_drop -v name=skills -- "$1/$CURSOR_INSTALL_RECORD"
}

install_cursor_skills() {
  local project_dir="$1" dest="$1/.cursor/skills" recorded skill path owned disabled
  if [[ -L "$project_dir/.cursor" || -L "$dest" ]]; then
    echo "  WARNING: Skipping Grok Build skills in symlinked .cursor/skills; existing skills may remain active." >&2
    return 0
  fi
  recorded="$(read_cursor_install "$project_dir" skills)" || return 1
  mkdir -p "$dest" || return 1
  for skill in $SITE_SKILLS ${SITE_OPTIONAL_SKILLS:-}; do
    path="$dest/$skill"
    owned=false
    disabled=false
    if grep -qxF -- "$skill" <<< "$recorded"; then
      owned=true
    fi
    if is_known_optional_skill "$skill" && ! is_optional_skill_enabled "$skill"; then
      disabled=true
    fi

    if [[ -e "$path" || -L "$path" ]] &&
       [[ "$owned" != true || -L "$path" || ! -d "$path" ]]; then
      # A symlink or non-directory at a recorded path isn't the copied skill.
      if [[ "$owned" == true ]]; then
        forget_cursor_skill "$project_dir" "$skill" || return 1
      fi
      if [[ "$disabled" == true ]]; then
        echo "  WARNING: Optional skill '$skill' was not requested, but .cursor/skills/$skill was left in place and may remain active." >&2
        echo "           Move it out of .cursor/skills to disable it." >&2
      else
        echo "  WARNING: Kept existing .cursor/skills/$skill; the HPC Assistant site copy was not installed." >&2
        echo "           Move it out of .cursor/skills and rerun init to install the site copy." >&2
      fi
      continue
    fi

    if [[ "$disabled" == true ]]; then
      [[ "$owned" == true ]] || continue
      # Release the name first so an interrupted removal can't claim a future
      # replacement. If removal fails, the next run will warn and leave it alone.
      forget_cursor_skill "$project_dir" "$skill" || return 1
      if [[ -d "$path" ]]; then
        rm -rf -- "$path" || return 1
        echo "  Removed disabled optional skill: $skill"
      fi
    else
      _copy_skill "$dest" "$skill" record_cursor_skill || return 1
    fi
  done
}

# Auto-review guidance for .cursor/permissions.json. The prefix is how a re-run replaces
# and teardown removes these entries without touching the user's own.
CURSOR_BLOCK_PREFIX="HPC Assistant: "
CURSOR_BLOCK_INSTRUCTIONS='[
  "Every call to the hpc MCP server should go through approval first, because it reaches the shared cluster.",
  "Any command that deletes files or directories should go through approval first, however it is written, including find -delete, shutil.rmtree, os.remove, unlink and rsync --delete.",
  "Any command that connects to another host over SSH, however it is assembled, should go through approval first."
]'

# Local mode only. The guard is a Grok Build hook: the one mechanism Grok Build offers that
# can ask or deny before a shell command, an MCP call or a file write. sandbox.json bounds
# what sandboxed shell commands can read and reach over the network, and permissions.json
# steers the Auto-review classifier. All three are merged into any file the user already
# has, and remove_cursor_guard undoes only what is set here. What is init's is recorded
# before it changes anything, so a run that stops part-way leaves a record that a retry
# and teardown can still go by.
install_cursor_guard() {
  local project_dir="$1" hooks_dir="$1/.cursor/hooks" added
  mkdir -p "$hooks_dir"
  cp "$SETUP_DIR/templates/cursor-guard.py" "$hooks_dir/hpc-guard.py" || return 1
  chmod +x "$hooks_dir/hpc-guard.py"
  # After the copy, as a skill is: a record written first claims the file even when
  # the copy failed, and teardown would delete an hpc-guard.py the user wrote.
  record_cursor_install "$project_dir" hooks hpc-guard.py || return 1

  # Written with ensure_ascii=False, so the user's own text in these files stays as they
  # wrote it rather than coming back as \u escapes.
  HPC_SETUP_DIR="$SETUP_DIR" python3 -I - "$project_dir/.cursor/hooks.json" <<'PYEOF' || return 1
import os, sys
sys.path.append(os.environ["HPC_SETUP_DIR"])
import hpc_json_file

path = sys.argv[1]
# Project hooks run from the project root, so a relative path survives moving the project.
# An absolute one would point at nothing, and failClosed would then block every action.
GUARD = ".cursor/hooks/hpc-guard.py"
# Each event gets its own call to the guard, so the script knows which answer to give.
EVENTS = {"beforeShellExecution": "shell", "beforeMCPExecution": "mcp", "preToolUse": "tool"}

cfg = hpc_json_file.load_object(path)
cfg.setdefault("version", 1)
hooks = cfg.get("hooks") if isinstance(cfg.get("hooks"), dict) else {}
cfg["hooks"] = hooks
for event, kind in EVENTS.items():
    existing = hooks.get(event)
    if not isinstance(existing, list):
        existing = []
    kept = [e for e in existing if not (isinstance(e, dict) and "hpc-guard.py" in str(e.get("command", "")))]
    # -I keeps the guard's own folder off sys.path, so a json.py beside it cannot stand in
    # for the standard library and answer for it.
    kept.append({"command": "python3 -I %s %s" % (GUARD, kind), "timeout": 10, "failClosed": True})
    hooks[event] = kept

hpc_json_file.write(path, cfg, ensure_ascii=False)
PYEOF

  added="$(merge_cursor_sandbox "$project_dir/.cursor/sandbox.json" plan)" || return 1
  record_cursor_install "$project_dir" sandbox "$added" || return 1
  merge_cursor_sandbox "$project_dir/.cursor/sandbox.json" apply || return 1

  HPC_SETUP_DIR="$SETUP_DIR" python3 -I - "$project_dir/.cursor/permissions.json" "$CURSOR_BLOCK_PREFIX" \
    "$CURSOR_BLOCK_INSTRUCTIONS" <<'PYEOF' || return 1
import json, os, sys
sys.path.append(os.environ["HPC_SETUP_DIR"])
import hpc_json_file

path, prefix, ours = sys.argv[1], sys.argv[2], [sys.argv[2] + s for s in json.loads(sys.argv[3])]
cfg = hpc_json_file.load_object(path)
auto = cfg.get("autoRun") if isinstance(cfg.get("autoRun"), dict) else {}
cfg["autoRun"] = auto
existing = auto.get("block_instructions")
if not isinstance(existing, list):
    existing = []
kept = [s for s in existing if not (isinstance(s, str) and s.startswith(prefix))]
auto["block_instructions"] = kept + ours

hpc_json_file.write(path, cfg, ensure_ascii=False)
PYEOF
}

# Sets readBoundary to "workspace" and networkPolicy.default to "deny" in sandbox.json,
# replacing whatever value either had. "plan" changes nothing and prints the keys the file
# does not have yet: only those are recorded as init's, so teardown removes them, and a
# key the user had set before stays at the value init gave it.
merge_cursor_sandbox() {
  HPC_SETUP_DIR="$SETUP_DIR" python3 -I - "$1" "$2" <<'PYEOF'
import os, sys
sys.path.append(os.environ["HPC_SETUP_DIR"])
import hpc_json_file

path, mode = sys.argv[1], sys.argv[2]
cfg = hpc_json_file.load_object(path)
policy = cfg.get("networkPolicy")
added = []
if "readBoundary" not in cfg:
    added.append("readBoundary")
if not isinstance(policy, dict):
    added.append("networkPolicy")
    policy = {}
if "default" not in policy:
    added.append("networkPolicy.default")
if mode == "plan":
    print("\n".join(added))
    sys.exit(0)

# Sandboxed shell commands read only the workspace and reach no network host by default,
# apart from Grok Build's own list of package-manager domains, which this file cannot
# remove. Grok Build ignores networkPolicyStrict, so one left by an earlier init is taken
# out.
cfg["readBoundary"] = "workspace"
policy["default"] = "deny"
cfg["networkPolicy"] = policy
if cfg.get("networkPolicyStrict") is True:
    del cfg["networkPolicyStrict"]
hpc_json_file.write(path, cfg, ensure_ascii=False)
PYEOF
}

# Removes the guard entries and the sandbox keys install_cursor_guard added, and nothing
# else. $2 is those keys, from the install record; $3 is "ours" when the record or a guard
# entry in hooks.json says .cursor/hooks/hpc-guard.py is init's. A file left with no
# content is removed. Each step says what it removed only once it has.
remove_cursor_guard() {
  local cursor_dir="$1/.cursor" sandbox_keys="$2" guard_file="$3"
  if [[ "$guard_file" == ours && -f "$cursor_dir/hooks/hpc-guard.py" ]]; then
    rm -f "$cursor_dir/hooks/hpc-guard.py" || return 1
    echo "  Removed .cursor/hooks/hpc-guard.py"
  fi
  rmdir "$cursor_dir/hooks" 2>/dev/null || true

  CURSOR_JSON_PREFIX="$CURSOR_BLOCK_PREFIX" CURSOR_JSON_KEYS="$sandbox_keys" \
    awk -f "$SETUP_DIR/frameworks/cursor-json.awk" -v op=guard_strip -- \
    "$cursor_dir/hooks.json" "$cursor_dir/sandbox.json" "$cursor_dir/permissions.json"
}

# Undoes configure_grok_build_project and the Grok Build part of configure_local_project:
# what the install record lists, and the guard entries, which carry their own marks.
# A .cursor/ that init never wrote to is left as it is.
remove_grok_build_project() {
  local project_dir="$1" cursor_dir="$1/.cursor" skills servers sandbox_keys hook_files
  local traces guard_file="" skill had_record=false
  [[ -d "$cursor_dir" ]] || return 0

  [[ ! -f "$project_dir/$CURSOR_INSTALL_RECORD" ]] || had_record=true
  skills="$(read_cursor_install "$project_dir" skills)" || return 1
  servers="$(read_cursor_install "$project_dir" mcpServers)" || return 1
  sandbox_keys="$(read_cursor_install "$project_dir" sandbox)" || return 1
  hook_files="$(read_cursor_install "$project_dir" hooks)" || return 1
  traces="$(CURSOR_JSON_PREFIX="$CURSOR_BLOCK_PREFIX" awk -f "$SETUP_DIR/frameworks/cursor-json.awk" \
    -v op=guard_traces -- "$cursor_dir/hooks.json" "$cursor_dir/permissions.json")" || return 1
  if grep -qxF 'hpc-guard.py' <<<"$hook_files" || grep -qxF 'hook entries' <<<"$traces"; then
    guard_file=ours
  fi

  remove_cursor_guard "$project_dir" "$sandbox_keys" "$guard_file" || return 1

  if [[ -n "$servers" ]]; then
    CURSOR_JSON_NAMES="$servers" awk -f "$SETUP_DIR/frameworks/cursor-json.awk" \
      -v op=mcp_drop -- "$cursor_dir/mcp.json" || return 1
  fi

  if [[ ! -L "$cursor_dir" && ! -L "$cursor_dir/skills" ]]; then
    while IFS= read -r skill; do
      [[ "$skill" =~ ^[A-Za-z0-9_][A-Za-z0-9._-]*$ ]] || continue
      if [[ -L "$cursor_dir/skills/$skill" ]]; then
        echo "  WARNING: Left symlinked skill .cursor/skills/$skill in place." >&2
      elif [[ -d "$cursor_dir/skills/$skill" ]]; then
        rm -rf "${cursor_dir:?}/skills/$skill" || return 1
        echo "  Removed .cursor/skills/$skill/"
      fi
    done <<<"$skills"
    rmdir "$cursor_dir/skills" 2>/dev/null || true
  elif [[ -n "$skills" ]]; then
    echo "  WARNING: Left skills in symlinked .cursor/skills in place." >&2
  fi

  if [[ "$had_record" == true ]]; then
    rm -f "$project_dir/$CURSOR_INSTALL_RECORD" || return 1
    echo "  Removed $CURSOR_INSTALL_RECORD"
  elif [[ -n "$traces" || -f "$cursor_dir/hooks/hpc-guard.py" ]]; then
    report_unrecorded_cursor_install "$project_dir"
  fi
  rmdir "$cursor_dir" 2>/dev/null || true
}

# A project set up before init kept a record. Its guard entries mark themselves and are
# gone by now; nothing says which servers, sandbox keys and skills were init's, so they
# stay, and this says which look like them.
report_unrecorded_cursor_install() {
  local cursor_dir="$1/.cursor" names name servers="" skills="" dir
  names="$(awk -f "$SETUP_DIR/frameworks/cursor-json.awk" -v op=mcp_names \
             -- "$cursor_dir/mcp.json" 2>/dev/null)" || names=""
  while IFS= read -r name; do
    if [[ "$name" == hpc ]] || { [[ -n "$name" ]] && grep -qxF -- "$name" <<<"$(all_site_remote_mcp_names)"; }; then
      servers+=" $name"
    fi
  done <<<"$names"
  for dir in "$cursor_dir"/skills/*/; do
    name="$(basename "$dir")"
    if [[ -d "$dir" ]] && ls -d "$SITES_DIR"/*/skills/"$name" >/dev/null 2>&1; then
      skills+=" $name"
    fi
  done
  echo "  NOTE: .cursor/ has HPC Assistant files but no install record (earlier builds kept"
  echo "        none), so only what marks itself as the installer's, the guard's entries in"
  echo "        hooks.json and permissions.json, was removed. Left as they are, since nothing"
  echo "        says they are not yours:"
  if [[ -f "$cursor_dir/hooks/hpc-guard.py" ]]; then
    echo "          .cursor/hooks/hpc-guard.py"
  fi
  if [[ -n "$servers" ]]; then
    echo "          servers in .cursor/mcp.json:$servers"
  fi
  if [[ -f "$cursor_dir/sandbox.json" ]]; then
    echo "          readBoundary and networkPolicy.default in .cursor/sandbox.json, if set"
  fi
  if [[ -n "$skills" ]]; then
    echo "          skills in .cursor/skills/:$skills"
  fi
  echo "        docs/LOCAL-MODE.md says how to remove them by hand."
}

# Refuses inference flags. Grok Build uses the models selected in Grok Build itself.
grok_build_check_options() {
  if [[ -n "${INFERENCE_OPTION:-}" ]]; then
    echo "ERROR: $INFERENCE_OPTION does not apply to Grok Build, which uses the models selected" >&2
    echo "       in Grok Build itself. Drop the inference options." >&2
    return 1
  fi
}

# The hpc bridge in .cursor/mcp.json. Called by register_hpc_mcp_server.
register_grok_build_hpc_mcp() {
  local project_dir="$1" target="$1/.cursor/mcp.json"
  shift
  mkdir -p "$project_dir/.cursor"

  # Recorded only once the file is written: teardown drops a recorded server by name, and
  # if this write failed, an hpc server already in the file would still be the user's.
  HPC_SETUP_DIR="$SETUP_DIR" python3 -I - "$target" "$@" <<'PYEOF' || return 1
import os, sys
sys.path.append(os.environ["HPC_SETUP_DIR"])
import hpc_json_file

path = sys.argv[1]
argv = sys.argv[2:]

config = hpc_json_file.load_object(path)
servers = config.setdefault("mcpServers", {})
servers["hpc"] = {"type": "stdio", "command": argv[0], "args": argv[1:]}

hpc_json_file.write(path, config, ensure_ascii=False)
PYEOF
  record_cursor_install "$project_dir" mcpServers hpc
}

launch_grok_build() {
  echo "Grok Build is not started from here: open the project folder in Grok Build."
  echo "It uses the models selected in the app, so no inference credentials are involved."
}

# Printed where the wizard would otherwise name an inference service.
grok_build_inference_summary() {
  printf '%s\n' "models selected in Grok Build"
}

# $1 is "init" or "setup". $2 is the project directory (init).
grok_build_next_steps() {
  local context="$1" project_dir="${2:-$PROJECT_DIR}"
  case "$context" in
    init)
      if [[ "${LOCAL_MODE:-false}" == "true" ]]; then
        echo "  Open this folder in Grok Build."
      else
        echo "  Open this folder in Grok Build over Remote-SSH to this login node."
      fi
      if [[ -f "$project_dir/.cursor/mcp.json" ]]; then
        echo "  Enable the servers from .cursor/mcp.json when Grok Build asks (Customize > MCP)."
      fi
      ;;
    setup)
      echo "To use the assistant:"
      echo "  Open this folder in Grok Build over Remote-SSH to this login node."
      if [[ -f "${PROJECT_DIR}/.cursor/mcp.json" ]]; then
        echo "  Enable the servers from .cursor/mcp.json when Grok Build asks (Customize > MCP)."
      fi
      ;;
  esac
}
