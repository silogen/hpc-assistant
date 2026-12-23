# Copyright Advanced Micro Devices, Inc.
#
# SPDX-License-Identifier: MIT
#
# Reads and validates a site's site.conf.
#
# This replaces the case statement that used to carry every site's facts in shell. A
# site is now a directory, and this is what turns its configuration file into the
# SITE_* variables the rest of setup/ already consumes.
#
# Bash, not Python: this runs on a login node, where /usr/bin/python3 may be 3.6.15
# (LUMI) or absent entirely. That also rules out YAML and TOML, which need a parser
# library even in Python. The floor is bash 3.2 — macOS still ships it, and in local
# mode the site directory is read on the user's own machine — so no associative arrays
# and no ${var,,}.
#
# The file is parsed, never sourced. Values are read as text and assigned, so a value
# containing $(...), backticks or a semicolon stays literal. A sourced file would be
# code, which makes validating it pointless.
#
# A '#' starts a comment anywhere on a line, so no value can contain one — a URL
# fragment has to be spelled some other way. The truncation is silent: a line whose
# value is entirely after a '#' simply reads as blank.

# ── Parsing ───────────────────────────────────────────────────────────────────

_sc_trim() {
  local s="$1"
  s="${s#"${s%%[![:space:]]*}"}"
  s="${s%"${s##*[![:space:]]}"}"
  printf '%s' "$s"
}

# A literal newline. Value-bearing lists are newline-separated, not space-joined:
# a value like `scontrol show *` holds both a space and a glob, which the schema
# promises to carry intact, and splitting on spaces destroyed exactly that.
_SC_NL=$'\n'

_sc_die() {
  echo "ERROR: $*" >&2
  return 1
}

# Every key the schema knows. An unrecognised key is an error rather than something
# ignored, because the failure to design against is an install that silently ends up
# with no skills because a key was misspelled.
_sc_known_key() {
  case "$1" in
    name|display_name) return 0 ;;
    skill|optional_skill) return 0 ;;
    optional_skill.*.description) return 0 ;;
    file.system_prompt|file.*.anthropic|file.*.aitta) return 0 ;;
    knowledge_base.kind|knowledge_base.collection) return 0 ;;
    knowledge_base.name|knowledge_base.url|knowledge_base.tool) return 0 ;;
    knowledge_base.description) return 0 ;;
    knowledge_base.docs.repo|knowledge_base.docs.subpath) return 0 ;;
    knowledge_base.docs.glob|knowledge_base.docs.file_type) return 0 ;;
    scheduler.backend|scheduler.command) return 0 ;;
    defaults.inference) return 0 ;;
    defaults.inference.api_base|defaults.inference.model) return 0 ;;
    defaults.inference.proxy_port) return 0 ;;
    # Singular here, plural in the rendered JSON: site.conf repeats a key to build a
    # list (`preamble.module` twice), while .hpc-assistant.json uses arrays, which is
    # why hpc-mcp reads `modules`/`commands`/`env`. hpc-mcp never sees this file.
    preamble.module|preamble.env.*|preamble.command) return 0 ;;
    preamble.apply_to_scheduler) return 0 ;;
    cluster.partition|cluster.gpus_per_node) return 0 ;;
    local_mode.supported|local_mode.transport|local_mode.remote_host) return 0 ;;
    local_mode.account_required) return 0 ;;
    local_mode.readable_path|local_mode.login_command|local_mode.env_probe) return 0 ;;
    x.*) return 0 ;;   # reserved for deliberate extension
    *) return 1 ;;
  esac
}

# Keys that hold exactly one value. Repeating one is a mistake, not an override.
_sc_single_valued() {
  case "$1" in
    skill|optional_skill|scheduler.command|preamble.module|preamble.command) return 1 ;;
    local_mode.readable_path|local_mode.login_command|local_mode.env_probe) return 1 ;;
    *) return 0 ;;
  esac
}

# ── Loading ───────────────────────────────────────────────────────────────────

# read_site_config <site-directory>
#
# Assigns the SITE_* variables the rest of setup/ consumes. Returns non-zero, with the
# site file named, if anything is wrong.
read_site_config() {
  local dir="$1"
  local file="$dir/site.conf"

  [[ -d "$dir" ]]  || { _sc_die "site directory not found: $dir"; return 1; }
  [[ -f "$file" ]] || { _sc_die "no site.conf in $dir"; return 1; }

  SITE_NAME=""
  SITE_DISPLAY_NAME=""
  SITE_SKILLS=""
  SITE_OPTIONAL_SKILLS=""
  SITE_OPTIONAL_SKILL_DESCRIPTIONS=""
  SITE_COLLECTION=""
  SITE_DOCS_REPO=""
  SITE_DOCS_SUBPATH=""
  SITE_DOCS_GLOB=""
  SITE_DOCS_FILE_TYPE=""
  SITE_KB_BACKEND=""
  SITE_HAS_REMOTE_MCP="false"
  SITE_REMOTE_MCP_NAME=""
  SITE_REMOTE_MCP_URL=""
  SITE_REMOTE_MCP_TOOL=""
  SITE_REMOTE_MCP_DESCRIPTION=""
  SITE_DEFAULT_INFERENCE=""
  SITE_DEFAULT_API_BASE=""
  SITE_DEFAULT_MODEL=""
  SITE_DEFAULT_PROXY_PORT=""
  SITE_PARTITION=""
  SITE_GPUS_PER_NODE=""
  SITE_SCHEDULER_BACKEND=""
  SITE_SCHEDULER_COMMANDS=""
  SITE_PREAMBLE_MODULES=""
  SITE_PREAMBLE_ENV=""
  SITE_PREAMBLE_COMMANDS=""
  SITE_PREAMBLE_APPLY_TO_SCHEDULER=""
  SITE_LOCAL_MODE_SUPPORTED="true"
  SITE_LOCAL_TRANSPORT=""
  SITE_LOCAL_REMOTE_HOST=""
  SITE_LOCAL_ACCOUNT_REQUIRED=""
  SITE_LOCAL_READABLE_PATHS=""
  SITE_LOCAL_LOGIN_COMMANDS=""
  SITE_LOCAL_ENV_PROBES=""
  SITE_FILE_SYSTEM_PROMPT=""
  SITE_FILE_OPENCODE_ANTHROPIC=""
  SITE_FILE_OPENCODE_AITTA=""
  SITE_DIR_RESOLVED="$dir"

  local seen_single=""
  local line key value lineno=0

  while IFS= read -r line || [[ -n "$line" ]]; do
    lineno=$((lineno + 1))
    line="${line%%#*}"
    [[ -z "${line//[[:space:]]/}" ]] && continue
    [[ "$line" != *"="* ]] && { _sc_die "$file:$lineno: not key = value: $line"; return 1; }

    key="$(_sc_trim "${line%%=*}")"
    value="$(_sc_trim "${line#*=}")"

    if ! _sc_known_key "$key"; then
      _sc_die "$file:$lineno: unknown key '$key'"
      return 1
    fi

    if _sc_single_valued "$key"; then
      case " $seen_single " in
        *" $key "*) _sc_die "$file:$lineno: duplicate key '$key'"; return 1 ;;
      esac
      seen_single="$seen_single $key"
    fi

    case "$key" in
      name)           SITE_NAME="$value" ;;
      display_name)   SITE_DISPLAY_NAME="$value" ;;

      skill)          SITE_SKILLS="${SITE_SKILLS:+$SITE_SKILLS }$value" ;;
      optional_skill) SITE_OPTIONAL_SKILLS="${SITE_OPTIONAL_SKILLS:+$SITE_OPTIONAL_SKILLS }$value" ;;
      optional_skill.*.description)
        # Flattened into a lookup list rather than an associative array: bash 3.2 has
        # none, and the shipped sites have one optional skill each.
        SITE_OPTIONAL_SKILL_DESCRIPTIONS="${SITE_OPTIONAL_SKILL_DESCRIPTIONS:+$SITE_OPTIONAL_SKILL_DESCRIPTIONS
}${key#optional_skill.}"
        SITE_OPTIONAL_SKILL_DESCRIPTIONS="${SITE_OPTIONAL_SKILL_DESCRIPTIONS%.description}	$value" ;;

      file.system_prompt)         SITE_FILE_SYSTEM_PROMPT="$value" ;;
      file.opencode.anthropic)    SITE_FILE_OPENCODE_ANTHROPIC="$value" ;;
      file.opencode.aitta)        SITE_FILE_OPENCODE_AITTA="$value" ;;
      # Another framework's finished file. Only opencode ships any today; the key is
      # accepted so a site can declare one without the reader refusing it.
      file.*)                     : ;;

      knowledge_base.kind)        SITE_KB_BACKEND="$value"
                                  [[ "$value" == "remote-mcp" ]] && SITE_HAS_REMOTE_MCP="true" ;;
      knowledge_base.collection)  SITE_COLLECTION="$value" ;;
      knowledge_base.name)        SITE_REMOTE_MCP_NAME="$value" ;;
      knowledge_base.url)         SITE_REMOTE_MCP_URL="$value" ;;
      knowledge_base.tool)        SITE_REMOTE_MCP_TOOL="$value" ;;
      knowledge_base.description) SITE_REMOTE_MCP_DESCRIPTION="$value" ;;
      knowledge_base.docs.repo)      SITE_DOCS_REPO="$value" ;;
      knowledge_base.docs.subpath)   SITE_DOCS_SUBPATH="$value" ;;
      knowledge_base.docs.glob)      SITE_DOCS_GLOB="$value" ;;
      knowledge_base.docs.file_type) SITE_DOCS_FILE_TYPE="$value" ;;

      scheduler.backend) SITE_SCHEDULER_BACKEND="$value" ;;
      scheduler.command) SITE_SCHEDULER_COMMANDS="${SITE_SCHEDULER_COMMANDS:+$SITE_SCHEDULER_COMMANDS$_SC_NL}$value" ;;
      defaults.inference)           SITE_DEFAULT_INFERENCE="$value" ;;
      defaults.inference.api_base)  SITE_DEFAULT_API_BASE="$value" ;;
      defaults.inference.model)     SITE_DEFAULT_MODEL="$value" ;;
      defaults.inference.proxy_port) SITE_DEFAULT_PROXY_PORT="$value" ;;

      preamble.module)  SITE_PREAMBLE_MODULES="${SITE_PREAMBLE_MODULES:+$SITE_PREAMBLE_MODULES$_SC_NL}$value" ;;
      # NAME<tab>value per line, the same flattening optional_skill.*.description uses:
      # bash 3.2 has no associative arrays. A tab cannot appear in the name, and the
      # value is taken verbatim to the end of the line, so the split is unambiguous.
      preamble.env.*)
        SITE_PREAMBLE_ENV="${SITE_PREAMBLE_ENV:+$SITE_PREAMBLE_ENV$_SC_NL}${key#preamble.env.}	$value" ;;
      preamble.command) SITE_PREAMBLE_COMMANDS="${SITE_PREAMBLE_COMMANDS:+$SITE_PREAMBLE_COMMANDS$_SC_NL}$value" ;;
      preamble.apply_to_scheduler) SITE_PREAMBLE_APPLY_TO_SCHEDULER="$value" ;;

      cluster.partition) SITE_PARTITION="$value" ;;
      cluster.gpus_per_node) SITE_GPUS_PER_NODE="$value" ;;

      local_mode.supported)     SITE_LOCAL_MODE_SUPPORTED="$value" ;;
      local_mode.transport)     SITE_LOCAL_TRANSPORT="$value" ;;
      local_mode.remote_host)   SITE_LOCAL_REMOTE_HOST="$value" ;;
      local_mode.account_required) SITE_LOCAL_ACCOUNT_REQUIRED="$value" ;;
      local_mode.readable_path) SITE_LOCAL_READABLE_PATHS="${SITE_LOCAL_READABLE_PATHS:+$SITE_LOCAL_READABLE_PATHS$_SC_NL}$value" ;;
      local_mode.login_command) SITE_LOCAL_LOGIN_COMMANDS="${SITE_LOCAL_LOGIN_COMMANDS:+$SITE_LOCAL_LOGIN_COMMANDS$_SC_NL}$value" ;;
      local_mode.env_probe)     SITE_LOCAL_ENV_PROBES="${SITE_LOCAL_ENV_PROBES:+$SITE_LOCAL_ENV_PROBES$_SC_NL}$value" ;;

      x.*) : ;;
    esac
  done < "$file"

  validate_site_config "$file" || return 1
}

# ── Validation ────────────────────────────────────────────────────────────────

validate_site_config() {
  local file="$1"
  local status=0
  local skill

  [[ -n "$SITE_NAME" ]]               || { _sc_die "$file: missing required key 'name'"; status=1; }

  # `name` becomes a directory component: the site's Chroma index and docs clone live
  # under it. Unchecked, `name = ..` put them in the shared data directory itself,
  # where ensure_local_chroma_kb's non-empty check then skips the build — the exact
  # collision per-site namespacing exists to prevent.
  case "$SITE_NAME" in
    [a-z0-9]*[!a-z0-9_.-]* | [!a-z0-9]* | *[!a-z0-9_.-]*)
      _sc_die "$file: name must match [a-z0-9][a-z0-9_.-]*, got '$SITE_NAME'"; status=1 ;;
    *.|*..*)
      _sc_die "$file: name must not contain '..' or end in '.', got '$SITE_NAME'"; status=1 ;;
  esac

  # A private site duplicated from another and left with the donor's name silently shares
  # its index. Not fatal — a site directory may legitimately be named differently from
  # the site — but worth saying out loud.
  local _base; _base="$(basename "$SITE_DIR_RESOLVED")"
  if [[ -n "$SITE_NAME" && "$SITE_NAME" != "$_base" ]]; then
    echo "WARNING: $file: name '$SITE_NAME' differs from the directory '$_base'." >&2
    echo "         The knowledge base and docs clone are keyed on name, so this site" >&2
    echo "         shares them with any other site also named '$SITE_NAME'." >&2
  fi

  # The directory name is an identifier and is lower case; the display name is prose,
  # and "LUMI" is an acronym that should not be printed as "lumi".
  [[ -n "$SITE_DISPLAY_NAME" ]] || SITE_DISPLAY_NAME="$SITE_NAME"
  [[ -n "$SITE_SKILLS" ]]             || { _sc_die "$file: no 'skill' lines"; status=1; }
  [[ -n "$SITE_KB_BACKEND" ]]         || { _sc_die "$file: missing 'knowledge_base.kind'"; status=1; }
  [[ -n "$SITE_SCHEDULER_BACKEND" ]]  || { _sc_die "$file: missing 'scheduler.backend'"; status=1; }
  [[ -n "$SITE_SCHEDULER_COMMANDS" ]] || { _sc_die "$file: no 'scheduler.command' lines"; status=1; }
  # Checked against the backends hpc-mcp can build, the way local_mode.transport and
  # defaults.inference are below. build_scheduler refuses an unknown name too, but only
  # once the bridge starts -- and a site with local_mode.supported = false never starts
  # one, so a typo there would not surface on the cluster at all.
  case "$SITE_SCHEDULER_BACKEND" in
    ""|slurm) ;;
    *) _sc_die "$file: unknown scheduler.backend '$SITE_SCHEDULER_BACKEND' (expected slurm)"
       status=1 ;;
  esac
  # Every site ships its own prompt. A system prompt is prose instructions, and prose
  # is what section 4 decided not to share: substituting a cluster name into a shared
  # template cannot make its filesystem advice or its container runtime right.
  [[ -n "$SITE_FILE_SYSTEM_PROMPT" ]] || { _sc_die "$file: missing 'file.system_prompt'"; status=1; }

  case "$SITE_KB_BACKEND" in
    remote-mcp)
      [[ -n "$SITE_REMOTE_MCP_URL" ]] || { _sc_die "$file: kind=remote-mcp needs knowledge_base.url"; status=1; }
      [[ -n "$SITE_REMOTE_MCP_TOOL" ]] || { _sc_die "$file: kind=remote-mcp needs knowledge_base.tool"; status=1; }
      ;;
    local-chroma)
      [[ -n "$SITE_DOCS_REPO" ]] || { _sc_die "$file: kind=local-chroma needs knowledge_base.docs.repo"; status=1; }
      [[ -n "$SITE_COLLECTION" ]] || { _sc_die "$file: kind=local-chroma needs knowledge_base.collection"; status=1; }
      ;;
    none) ;;
    *) _sc_die "$file: unknown knowledge_base.kind '$SITE_KB_BACKEND'"; status=1 ;;
  esac

  # Rendered unquoted into .hpc-assistant.json, so anything but a JSON boolean makes a
  # file the bridge cannot parse.
  case "${SITE_PREAMBLE_APPLY_TO_SCHEDULER:-}" in
    ""|true|false) ;;
    *) _sc_die "$file: preamble.apply_to_scheduler must be true or false"
       status=1 ;;
  esac

  # preamble.env.<NAME> becomes `export <NAME>=...` in every dispatched script, so the
  # name has to be one a shell will accept. Refusing here beats a preamble that fails
  # at the top of every remote command with a message about the variable, not the site.
  local _env_line _env_name
  while IFS= read -r _env_line; do
    [[ -n "$_env_line" ]] || continue
    _env_name="${_env_line%%	*}"
    [[ "$_env_name" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || {
      _sc_die "$file: preamble.env.$_env_name is not a valid environment variable name"
      status=1
    }
  done <<< "${SITE_PREAMBLE_ENV:-}"

  # Every declared skill must exist in this site's own directory. There is no second
  # place to look: a missing skill is an error, not a fallback.
  for skill in $SITE_SKILLS ${SITE_OPTIONAL_SKILLS:-}; do
    [[ -d "$SITE_DIR_RESOLVED/skills/$skill" ]] || {
      _sc_die "$file: declared skill not found: $SITE_DIR_RESOLVED/skills/$skill"
      status=1
    }
  done

  # An optional skill the user is asked about must say what it is.
  local opt
  for opt in ${SITE_OPTIONAL_SKILLS:-}; do
    case "$SITE_OPTIONAL_SKILL_DESCRIPTIONS" in
      # Anchored to a record start: an unanchored match let `geak` pass on the
      # strength of `foo-geak`, and the runtime lookup then found nothing and fell
      # back to the literal string "optional skill".
      "$opt	"* | *"$_SC_NL$opt	"*) ;;
      *) _sc_die "$file: optional_skill '$opt' has no .description"; status=1 ;;
    esac
  done

  # Files the site says it ships must be there. A name that does not resolve used to
  # be silent twice over: unchecked here, and unread by the renderer, which went by
  # hardcoded filenames instead.
  local _fk _fv
  for _fk in system_prompt opencode.anthropic opencode.aitta; do
    case "$_fk" in
      system_prompt)     _fv="$SITE_FILE_SYSTEM_PROMPT" ;;
      opencode.anthropic) _fv="$SITE_FILE_OPENCODE_ANTHROPIC" ;;
      opencode.aitta)    _fv="$SITE_FILE_OPENCODE_AITTA" ;;
    esac
    [[ -n "$_fv" ]] || continue
    [[ -f "$SITE_DIR_RESOLVED/$_fv" ]] || {
      _sc_die "$file: file.$_fk names a missing file: $_fv"
      status=1
    }
  done

  # Compared literally against "false" by both the reader and the installer, so a site
  # writing FALSE, no or 0 to forbid local mode would have had it enabled — failing
  # open on a decision about whether a centre permits remote access at all.
  case "$SITE_LOCAL_MODE_SUPPORTED" in
    true|false) ;;
    *) _sc_die "$file: local_mode.supported must be true or false, got '$SITE_LOCAL_MODE_SUPPORTED'"; status=1 ;;
  esac

  # Checked here rather than left to hpc-mcp's loader, which only fails once the
  # bridge starts. `local` is a real transport, but not a legal one for local mode:
  # it runs commands where the bridge runs, so a laptop would execute sbatch on the
  # laptop. Local mode means the agent is local and the cluster is reached by ssh.
  case "${SITE_LOCAL_TRANSPORT:-}" in
    ""|ssh) ;;
    local)
      _sc_die "$file: local_mode.transport = local would run scheduler commands on the machine the agent runs on; local mode requires ssh"
      status=1 ;;
    *)
      _sc_die "$file: unknown local_mode.transport '$SITE_LOCAL_TRANSPORT' (expected ssh)"
      status=1 ;;
  esac

  # Declared as a count, not "some" or "yes": it becomes default_gpus_per_node, which
  # the bridge reads as an integer. 0 is how a site that requests GPUs by type, with its
  # own --gres syntax, stops --gpus-per-node=1 from being added to every job.
  # Unset is left alone: [!0-9] needs a character, so an empty value never matches.
  case "$SITE_GPUS_PER_NODE" in
    *[!0-9]*)
      _sc_die "$file: cluster.gpus_per_node must be a non-negative integer, got '$SITE_GPUS_PER_NODE'"
      status=1 ;;
  esac

  case "$SITE_LOCAL_ACCOUNT_REQUIRED" in
    ""|true|false) ;;
    *) _sc_die "$file: local_mode.account_required must be true or false, got '$SITE_LOCAL_ACCOUNT_REQUIRED'"; status=1 ;;
  esac

  # A typo here used to fall through to a working config for the wrong backend.
  case "${SITE_DEFAULT_INFERENCE:-}" in
    ""|anthropic|aitta|custom-openai) ;;
    *) _sc_die "$file: unknown defaults.inference '$SITE_DEFAULT_INFERENCE' (expected anthropic, aitta or custom-openai)"; status=1 ;;
  esac

  # A host alias, not a user@hostname: that is what keeps credentials out of the
  # assistant and leaves ProxyJump, MFA and ControlMaster under the user's control.
  if [[ -n "$SITE_LOCAL_REMOTE_HOST" && "$SITE_LOCAL_REMOTE_HOST" == *"@"* ]]; then
    _sc_die "$file: local_mode.remote_host must be an SSH alias, not user@hostname"
    status=1
  fi

  # A site that cannot be used from a laptop should not appear to describe how.
  if [[ "$SITE_LOCAL_MODE_SUPPORTED" == "false" ]]; then
    if [[ -n "$SITE_LOCAL_TRANSPORT$SITE_LOCAL_REMOTE_HOST$SITE_LOCAL_READABLE_PATHS$SITE_LOCAL_LOGIN_COMMANDS$SITE_LOCAL_ENV_PROBES$SITE_LOCAL_ACCOUNT_REQUIRED" ]]; then
      _sc_die "$file: local_mode.supported = false, but other local_mode.* keys are set"
      status=1
    fi
  fi

  return $status
}

# ── Discovery ─────────────────────────────────────────────────────────────────

# list_site_names — every site shipped in this installation, one per line.
list_site_names() {
  local dir
  for dir in "$SITES_DIR"/*/; do
    [[ -f "$dir/site.conf" ]] || continue
    basename "$dir"
  done
}
