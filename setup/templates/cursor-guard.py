#!/usr/bin/env python3
# Copyright Advanced Micro Devices, Inc.
#
# SPDX-License-Identifier: MIT
#
# Grok Build hook for HPC Assistant local mode. hpc-assistant-init installs this as
# .cursor/hooks/hpc-guard.py and registers it in .cursor/hooks.json once per event:
#
#   shell  beforeShellExecution  the OpenCode local-mode bash policy: allow a short list of
#                                read-only commands, deny file commands with a path and
#                                paths outside the project, ask for everything else; deny
#                                recursive forced delete and commands that name a policy
#                                file; ask for raw ssh/rsync and Slurm or rm commands
#   mcp    beforeMCPExecution    ask before every call to the hpc bridge (see below)
#   tool   preToolUse            keep every tool that runs here inside the project (a read
#                                may also reach Grok Build's own folders), and deny writes
#                                to the policy files whatever the tool
#
# It only ever makes Grok Build stricter. "allow" means no objection, and the user's own
# approval settings still apply. Any error exits non-zero, which the hook definition
# (failClosed) turns into a block.
#
# Limits, stated plainly: shell commands are matched as text, as OpenCode matches them. A
# command that hides another inside a string (python3 -c, bash -c) is asked about, not
# understood. Policy files are the exception: each word is read as bash would read it,
# quotes and all, so `.cursor/hook''s` and `.cursor//hooks` are the same path. A glob
# that could match a policy file is denied; a variable or command whose value could make
# one is asked about, since the guard cannot see its value.
#
# Two answers here were not applied by Grok Build when tested (Dec 2026): the "ask" for a
# command outside the sandbox, which did not appear for commands on the user's command
# allowlist, and the "ask" for an hpc bridge call, which never appeared at all. Both are
# kept because Grok Build documents them, and the mcp hook still fails closed. The per-call
# prompt for the bridge comes from Grok Build's Allowlist mode with no MCP tools
# allowlisted.

import json
import os
import posixpath
import re
import sys

ALLOW, ASK, DENY = "allow", "ask", "deny"

# Files that set the assistant's policy. Writes to them are denied, and so is a shell
# command that names them. This is the one list: the shell rule matches it as text and as
# what a glob or variable could expand to, and the file tools by path. A name in
# POLICY_NAMES is a policy file wherever it is; the others only under .cursor/, and a
# directory there protects everything in it, the guard itself included.
POLICY_NAMES = (".hpc-assistant.json", "AGENTS.md", "CLAUDE.md", "opencode.json")
CURSOR_POLICY_FILES = (
    "hooks.json", "sandbox.json", "mcp.json", "permissions.json", "hpc-assistant-install.json",
)
CURSOR_POLICY_DIRS = ("hooks",)
# The guard's own name is refused as text too, wherever it is.
POLICY_MARKERS = POLICY_NAMES + ("hpc-guard",) + tuple(
    ".cursor/" + name for name in CURSOR_POLICY_FILES + CURSOR_POLICY_DIRS
)

# Commands that reach the cluster around the bridge, or change jobs or files.
ASK_WORDS = ("ssh", "scp", "sftp", "rsync", "sbatch", "srun", "salloc", "scancel", "rm")
DENY_WORDS = ("chown", "mkfs", "dd", "reboot", "shutdown", "killall")

# OpenCode's local-mode bash rules, in OpenCode's order: the last rule that matches a
# command decides, and "*" first makes anything unmatched an ask. "*" matches any text.
# tests/test_cursor_guard.py checks this against what apply_local_permission_overlay
# writes into opencode.json, so the two stay the same policy.
SHELL_RULES = (
    ("*", ASK),
    ("pwd", ALLOW), ("whoami", ALLOW), ("hostname", ALLOW), ("env", ALLOW),
    ("date *", ALLOW), ("echo *", ALLOW), ("which *", ALLOW),
    ("git *", ASK), ("module *", ASK),
    ("sinfo", ALLOW), ("sinfo *", ALLOW), ("squeue", ALLOW), ("squeue *", ALLOW),
    ("sacct", ALLOW), ("sacct *", ALLOW), ("scontrol show *", ALLOW),
    ("sbatch *", ASK), ("scancel *", ASK), ("srun *", ASK), ("salloc *", ASK),
    ("rm *", ASK), ("chmod *", ASK), ("singularity *", ASK), ("apptainer *", ASK),
    ("ssh *", ASK), ("scp *", ASK), ("sftp *", ASK), ("rsync *", ASK),
    ("sshfs *", ASK), ("fusermount *", ASK), ("umount *", ASK),
    ("git status", ALLOW), ("git status *", ALLOW), ("git diff", ALLOW), ("git diff *", ALLOW),
    ("git log", ALLOW), ("git log *", ALLOW), ("git show", ALLOW), ("git show *", ALLOW),
    ("git branch", ALLOW), ("git branch *", ALLOW),
    ("git remote -v", ALLOW), ("git remote -v *", ALLOW),
    ("git rev-parse", ALLOW), ("git rev-parse *", ALLOW),
    ("ls *", DENY), ("ls -R *", DENY), ("cat *", DENY), ("head *", DENY), ("tail *", DENY),
    ("wc *", DENY), ("find *", DENY), ("grep *", DENY), ("diff *", DENY), ("du *", DENY),
    ("ls", ALLOW), ("ls -l", ALLOW), ("ls -la", ALLOW), ("ls -lh", ALLOW), ("ls -1", ALLOW),
    ("ls -al", ALLOW), ("ls -F", ALLOW), ("ls .", ALLOW),
    ("* /*", DENY), ("* ~", DENY), ("* ~*", DENY), ("* ~/*", DENY),
    ("* ..", DENY), ("* ../*", DENY), ("* */..*", DENY),
    ("* opencode.json", DENY), ("* */opencode.json", DENY),
    ("* .hpc-assistant.json", DENY), ("* */.hpc-assistant.json", DENY),
    ("* AGENTS.md", DENY), ("* */AGENTS.md", DENY),
    ("* CLAUDE.md", DENY), ("* */CLAUDE.md", DENY),
    ("rm -rf *", DENY), ("chown *", DENY), ("dd *", DENY), ("mkfs *", DENY),
    ("kill -9 *", DENY), ("killall *", DENY), ("reboot *", DENY), ("shutdown *", DENY),
)

# Tools that only read. Their paths must be inside the project or one of Grok Build's own
# folders below; anything else whose path argument is a policy file is denied.
READ_TOOLS = {"Read", "Grep", "Glob", "ListDir", "SemanticSearch", "Search"}
PATH_KEY = re.compile(r"path|file|target", re.IGNORECASE)
CONTENT_KEY = re.compile(r"content|string|text|code|diff|patch", re.IGNORECASE)
# A tool the harness routes to a server rather than running here. Its paths are on the
# cluster, where the bridge bounds them, so this machine's project does not apply.
MCP_TOOL = re.compile(r"mcp[:._-]", re.IGNORECASE)
# A value that is a path by its shape, for a key whose name does not say so. Grok Build
# does not promise what it calls the key, and uri= reached outside the project while
# path= was refused.
PATH_SHAPE = ("/", "~/", "./", "../")
# Keys whose text may start with a slash without naming a file here: a search pattern, or
# a command line, which the shell hook reads for itself.
NOT_A_PATH_KEY = frozenset({"pattern", "query", "regex", "command"})

# Folders outside the project that the agent reads as part of its own work: large tool
# output and terminal state (projects/), skills, rules, plugins and plans. Not all under
# .cursor/ -- ~/.claude/skills is a shared skill library. Reads only: a skill, rule or
# plugin written there is read as instructions by every later session.
AGENT_READ_DIRS = (
    "~/.cursor/projects", "~/.cursor/skills", "~/.cursor/skills-cursor", "~/.cursor/rules",
    "~/.cursor/plugins", "~/.cursor/plans", "~/.claude/skills",
)


def word_pattern(words):
    return re.compile(r"(?<!\w)(?:%s)(?!\w)" % "|".join(re.escape(w) for w in words))


def glob_pattern(glob):
    return re.compile("".join(".*" if c == "*" else re.escape(c) for c in glob), re.DOTALL)


ASK_RE = word_pattern(ASK_WORDS)
DENY_RE = word_pattern(DENY_WORDS)
KILL_RE = re.compile(r"(?<!\w)kill\s+(?:-9|-KILL|-SIGKILL|-s\s+(?:9|KILL|SIGKILL))(?!\w)")
RM_RE = re.compile(r"(?<!\w)rm(?!\w)([^;&|\n]*)")
COMPILED_RULES = tuple((glob_pattern(glob), action) for glob, action in SHELL_RULES)
# A command run inside another, whose text no rule sees as a command of its own.
SUBSTITUTION = ("$(", "`", "<(", ">(")
# File-descriptor duplication (2>&1) and &>, so that their & is not read as a separator.
FD_DUP = re.compile(r"[0-9]*[<>]&[0-9-]+")
SEPARATOR = re.compile(r"\|\||&&|[;|&\n]")
# bash reads a redirect and its target as two words with or without a space. The
# rules are globs with the space written in ("* /*"), so `>/etc/x` is spaced out first.
REDIRECT = re.compile(r">>|>|<")
# A redirect to /dev/null, stdout or stderr reaches no file, and `2>/dev/null` is common
# enough that refusing it would teach people to turn the guard off. It is taken out
# before the operator is spaced out, so the path rules never see it.
DEV_STREAM = re.compile(r"[0-9]*(?:>>?|<)\s*/dev/(?:null|stdout|stderr)(?![\w./-])")


def recursive_force_rm(command):
    """True for an rm whose flags include both recursive and force, short or long."""
    for args in RM_RE.findall(command):
        flags = [token for token in args.split() if token.startswith("-")]
        short = "".join(token[1:] for token in flags if not token.startswith("--"))
        longs = {token for token in flags if token.startswith("--")}
        recursive = "r" in short.lower() or "--recursive" in longs
        forced = "f" in short or "--force" in longs
        if recursive and forced:
            return True
    return False


# A shell word, read for the paths it can name, is a list of pieces: (TEXT, character), or
# a wildcard. ONE is any one character but "/" (? and [...]), RUN any run of those (*),
# and ANY any text at all. ANY comes from a brace expansion ("{") or from a variable or a
# command inside the command ("$"), whose value the guard cannot see.
TEXT, ONE, RUN, ANY = "text", "one", "run", "any"
WORD_END = frozenset(" \t\n;&|<>()")
NAME_START = frozenset("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ_")
NAME_CHARS = NAME_START | frozenset("0123456789")
# Longer words with a wildcard in them are asked about rather than matched.
MAX_WILD_WORD = 512


def text_pieces(text):
    return [(TEXT, c) for c in text]


class Unclosed(Exception):
    """A quote or expansion that never closes. `at` is where it opens."""

    def __init__(self, at):
        super().__init__(at)
        self.at = at


def skip_quoted(command, j):
    """Past the quote that opens at command[j], or -1 if it never closes."""
    end = command.find(command[j], j + 1)
    return end + 1 if end >= 0 else -1


def bracket_end(command, start):
    """Where the "]" that closes the bracket expression opened at `start` is, as bash reads
    one, or -1 if there is none, in which case the "[" is plain text. A "]" right after
    the "[" or its "!" or "^" is a member, as is one inside [:class:], [=c=] or [.c.]."""
    j = start + 1
    if command[j:j + 1] in ("!", "^"):
        j += 1
    if command[j:j + 1] == "]":
        j += 1
    while j < len(command):
        c = command[j]
        if c == "\\":
            j += 2
        elif c in "'\"":
            j = skip_quoted(command, j)
            if j < 0:
                return -1
        elif c in WORD_END or c == "/":
            return -1
        elif c == "[" and command[j + 1:j + 2] in (":", "=", "."):
            close = command.find(command[j + 1] + "]", j + 2)
            j = close + 2 if close >= 0 else j + 1
        elif c == "]":
            return j
        else:
            j += 1
    return -1


def brace_end(command, start):
    """Where the "}" that closes the brace expansion opened at `start` is, or -1 if the
    word ends first or the braces hold no "," or "..", in which case bash leaves them."""
    depth, j = 0, start
    while j < len(command):
        c = command[j]
        if c == "\\":
            j += 2
            continue
        if c in "'\"":
            j = skip_quoted(command, j)
            if j < 0:
                return -1
            continue
        if c in WORD_END:
            return -1
        if c == "{":
            depth += 1
        elif c == "}" and j > start + 1:
            depth -= 1
            if depth == 0:
                inside = command[start:j]
                return j if "," in inside or ".." in inside else -1
        j += 1
    return -1


def expansion(command, i, word, quoted):
    """A variable or a command inside the command at command[i], which could be any text.
    Returns where it ends."""
    if command[i] == "`":
        end = command.find("`", i + 1)
    else:
        nxt = command[i + 1:i + 2]
        if nxt == "(":
            depth, end = 0, -1
            for j in range(i + 1, len(command)):
                depth += {"(": 1, ")": -1}.get(command[j], 0)
                if depth == 0:
                    end = j
                    break
        elif nxt == "{":
            end = command.find("}", i + 2)
        elif nxt == "'" and not quoted:
            end = i + 2
            while end < len(command) and command[end] != "'":
                end += 2 if command[end] == "\\" else 1
            end = end if end < len(command) else -1
        elif nxt == '"' and not quoted:
            return double_quoted(command, i + 2, word)
        elif nxt and nxt in NAME_START:
            end = i + 1
            while end + 1 < len(command) and command[end + 1] in NAME_CHARS:
                end += 1
        elif nxt and nxt in "0123456789?$!#@*-":
            end = i + 1
        else:
            word.append((TEXT, "$"))
            return i + 1
    if end < 0:
        raise Unclosed(i)
    word.append((ANY, "$"))
    return end + 1


def double_quoted(command, i, word):
    start = i - 1
    while i < len(command):
        c = command[i]
        if c == '"':
            return i + 1
        if c == "\\" and command[i + 1:i + 2] in ("$", "`", '"', "\\", "\n"):
            if command[i + 1] != "\n":
                word.append((TEXT, command[i + 1]))
            i += 2
        elif c in "$`":
            i = expansion(command, i, word, quoted=True)
        else:
            word.append((TEXT, c))
            i += 1
    raise Unclosed(start)


def read_words(command):
    """The command's words as pieces, with quotes and backslashes removed as bash removes
    them. Raises Unclosed for a quote or expansion that never closes."""
    words, word, i = [], [], 0
    while i < len(command):
        c = command[i]
        if c in WORD_END:
            if word:
                words.append(word)
                word = []
            i += 1
        elif c == "\\":
            if command[i + 1:i + 2] not in ("", "\n"):
                word.append((TEXT, command[i + 1]))
            i += 2
        elif c == "'":
            end = skip_quoted(command, i)
            if end < 0:
                raise Unclosed(i)
            word += text_pieces(command[i + 1:end - 1])
            i = end
        elif c == '"':
            i = double_quoted(command, i + 1, word)
        elif c in "$`":
            i = expansion(command, i, word, quoted=False)
        elif c in "*?":
            word.append((RUN if c == "*" else ONE, c))
            i += 1
        elif c == "[" and bracket_end(command, i) > 0:
            word.append((ONE, c))
            i = bracket_end(command, i) + 1
        elif c == "{" and brace_end(command, i) > 0:
            word.append((ANY, "{"))
            i = brace_end(command, i) + 1
        else:
            word.append((TEXT, c))
            i += 1
    if word:
        words.append(word)
    return words


def shell_words(command):
    """The command's words, and whether it could be read whole. A quote or expansion that
    never closes is dropped and the rest read again, so a policy path after it is still
    found: bash would refuse the command, but the guard must not answer less than deny
    for it on that account."""
    whole = True
    while True:
        try:
            return read_words(command), whole
        except Unclosed as unclosed:
            command = command[:unclosed.at] + command[unclosed.at + 1:]
            whole = False


def tidy(word):
    """The word without what changes no path: repeated slashes and "./" steps."""
    out = []
    for piece in word:
        if piece == (TEXT, "/") and out and out[-1] == (TEXT, "/"):
            continue
        out.append(piece)
        if (piece == (TEXT, "/") and len(out) >= 2 and out[-2] == (TEXT, ".")
                and (len(out) == 2 or out[-3] == (TEXT, "/"))):
            del out[-2:]
    return out


# The paths of the policy files, as piece lists: a bare name, or anything ending in
# "/name" or "=name" (an option's value).
_PREFIXES = ([], [(ANY, "")] + text_pieces("/"), [(ANY, "")] + text_pieces("="))
POLICY_PATHS = [prefix + text_pieces(name) for prefix in _PREFIXES for name in POLICY_NAMES]
POLICY_PATHS += [prefix + text_pieces(".cursor/" + name)
                 for prefix in _PREFIXES for name in CURSOR_POLICY_FILES]
POLICY_PATHS += [prefix + text_pieces(".cursor/" + name) + rest
                 for prefix in _PREFIXES for name in CURSOR_POLICY_DIRS
                 for rest in ([], text_pieces("/") + [(ANY, "")])]
POLICY_PATH_RE = re.compile("|".join(
    "".join(re.escape(c) if kind == TEXT else ".*" for kind, c in path) for path in POLICY_PATHS
), re.DOTALL)


def overlap(a, b):
    """Whether one character can fit both pieces."""
    if a[0] == TEXT and b[0] == TEXT:
        return a[1] == b[1]
    if a[0] == TEXT:
        a, b = b, a
    if b[0] == TEXT:
        return a[0] == ANY or b[1] != "/"
    return True


def could_be(word, path):
    """Whether some text fits both piece lists: one the word can expand to, and the path."""
    stars = (RUN, ANY)
    seen, todo = set(), [(0, 0)]
    while todo:
        state = todo.pop()
        if state in seen:
            continue
        seen.add(state)
        i, j = state
        if i == len(word) and j == len(path):
            return True
        a = word[i] if i < len(word) else None
        b = path[j] if j < len(path) else None
        if a and a[0] in stars:
            todo.append((i + 1, j))
        if b and b[0] in stars:
            todo.append((i, j + 1))
        if a and b and overlap(a, b):
            todo.append((i if a[0] in stars else i + 1, j if b[0] in stars else j + 1))
    return False


def policy_naming(command, cwd):
    """DENY if a word is a policy file's path or a glob that could match one, ASK if a word
    could only expand to one through a value the guard cannot see, None otherwise.
    Relative words are also read from `cwd`, which a cd earlier in the session can move.
    Every word is read before ASK is answered, so a later DENY wins."""
    words, whole = shell_words(command)
    prefix = text_pieces(cwd.rstrip("/") + "/") if cwd else []
    unresolved = not whole
    for word in map(tidy, words):
        runs = "".join(c if kind == TEXT else "\0" for kind, c in word).split("\0")
        if any(marker in run for run in runs for marker in POLICY_MARKERS):
            return DENY
        if all(kind == TEXT for kind, _ in word):
            text = "".join(c for _, c in word)
            if any(marker in posixpath.normpath(text) for marker in POLICY_MARKERS):
                return DENY
            if cwd and POLICY_PATH_RE.fullmatch(posixpath.normpath(posixpath.join(cwd, text))):
                return DENY
            continue
        if len(word) > MAX_WILD_WORD:
            unresolved = True
            continue
        readings = [word] + ([prefix + word] if prefix and word[0] != (TEXT, "/") else [])
        if any(could_be(reading, path) for reading in readings for path in POLICY_PATHS):
            if any(kind in (ONE, RUN) or c == "{" for kind, c in word):
                return DENY
            unresolved = True
    return ASK if unresolved else None


def rule_for(segment):
    decision = ASK
    for pattern, action in COMPILED_RULES:
        if pattern.fullmatch(segment):
            decision = action
    return decision


def decide_shell(payload):
    command = payload.get("command") or ""
    if DENY_RE.search(command) or KILL_RE.search(command) or recursive_force_rm(command):
        return DENY, "a recursive forced delete, or an ownership, kill or disk command"
    naming = policy_naming(command, payload.get("cwd") or "")
    if naming == DENY or any(marker in command for marker in POLICY_MARKERS):
        return DENY, "the command names a file that sets the assistant's policy"
    plain = DEV_STREAM.sub(" ", FD_DUP.sub(" ", command).replace("&>", ">"))
    plain = REDIRECT.sub(r" \g<0> ", plain)
    segments = [s.strip() for s in SEPARATOR.split(plain)]
    decisions = {rule_for(s) for s in segments if s}
    if DENY in decisions:
        return DENY, ("a file command with a path, or a path outside the project. Use Read, "
                      "Glob and Grep inside the project")
    if naming == ASK:
        return ASK, ("a path the guard cannot read: a variable, a command inside the command, "
                     "or an unclosed quote, whose value could be a policy file")
    if ASK_RE.search(command):
        return ASK, "raw ssh or file transfer, or a Slurm or rm command"
    if any(marker in command for marker in SUBSTITUTION):
        return ASK, "a command that runs another command inside it"
    if ASK in decisions:
        return ASK, "a command that is not on the guard's list of read-only commands"
    if payload.get("sandbox") is False:
        return ASK, "the command runs outside the sandbox"
    return ALLOW, ""


def decide_mcp(payload):
    # The bridge is the only route to the cluster, so every call to it is asked about.
    # An unnamed server is asked about too, rather than trusted.
    # Compared without case or surrounding space: Grok Build does not promise either,
    # and a server reported as HPC is the same route as one reported as hpc.
    name = (payload.get("mcp_server_name") or "").strip().casefold()
    if name in ("", "hpc"):
        return ASK, "a call to the hpc bridge, the route to the cluster"
    return ALLOW, ""


def path_values(value, key=""):
    if isinstance(value, dict):
        for child_key, child in value.items():
            yield from path_values(child, child_key)
    elif isinstance(value, list):
        for child in value:
            yield from path_values(child, key)
    elif isinstance(value, str) and not CONTENT_KEY.search(key):
        if PATH_KEY.search(key) or (
                value.startswith(PATH_SHAPE) and key.lower() not in NOT_A_PATH_KEY):
            yield value


def is_policy_path(path):
    # Wider than the shell rule under .cursor/: a file tool names its path outright, so
    # every JSON file there can be refused without refusing commands that merely read.
    normal = os.path.normpath(path).replace(os.sep, "/")
    base = os.path.basename(normal)
    if base in POLICY_NAMES:
        return True
    parts = normal.split("/")
    return ".cursor" in parts and (
        base.endswith(".json") or any(name in parts for name in CURSOR_POLICY_DIRS))


def is_within(path, root):
    return path == root or path.startswith(root.rstrip(os.sep) + os.sep)


def leaves_the_project(payload, reading):
    """True when a path in tool_input is outside the project -- for a read, outside the
    project and the folders Grok Build reads for its own work -- False when every path is
    inside, and None when the guard cannot tell where the project is. Symlinks are
    followed, so a link inside the project cannot reach out of it."""
    roots = payload.get("workspace_roots") or ([payload["cwd"]] if payload.get("cwd") else [])
    if not roots:
        return None
    base = payload.get("cwd") or roots[0]
    allowed = [os.path.realpath(r) for r in roots]
    if reading:
        allowed += [os.path.realpath(os.path.expanduser(d)) for d in AGENT_READ_DIRS]
    for path in path_values(payload.get("tool_input") or {}):
        full = os.path.realpath(os.path.join(base, os.path.expanduser(path)))
        if not any(is_within(full, root) for root in allowed):
            return True
    return False


def decide_read(payload):
    outside = leaves_the_project(payload, reading=True)
    if outside is None:
        return DENY, "a read when the guard cannot tell where the project is"
    if outside:
        return DENY, "a read outside the project. Stay inside the project directory"
    return ALLOW, ""


def decide_tool(payload):
    # Reading a policy file is fine, so the read tools are answered before the write
    # check below; it is writing one that is refused.
    if payload.get("tool_name") in READ_TOOLS:
        return decide_read(payload)
    # Before the MCP exemption: a tool routed to a server can still be handed a path on
    # this machine, and the policy files are the one thing no tool may write.
    for path in path_values(payload.get("tool_input") or {}):
        if is_policy_path(path):
            return DENY, "a write to a file that sets the assistant's policy"
    # An MCP tool names cluster paths, which the bridge bounds. Everything else runs
    # here, including tools the guard does not know by name, so the project applies.
    if MCP_TOOL.match(payload.get("tool_name") or ""):
        return ALLOW, ""
    outside = leaves_the_project(payload, reading=False)
    # Asked, not refused: with no project to measure against the guard cannot say the
    # write is outside, and refusing every write would leave no way to work.
    if outside is None:
        return ASK, "a write the guard cannot place: it cannot tell where the project is"
    if outside:
        # "a path", not "a write": this branch also answers for a tool the guard does
        # not know by name, where it cannot tell a read from a write.
        return DENY, "a path outside the project. Stay inside the project directory"
    return ALLOW, ""


DECIDERS = {"shell": decide_shell, "mcp": decide_mcp, "tool": decide_tool}


def main(argv):
    kind = argv[1] if len(argv) > 1 else ""
    decide = DECIDERS.get(kind)
    if decide is None:
        raise SystemExit("hpc-guard: unknown hook %r" % kind)

    payload = json.load(sys.stdin)
    permission, reason = decide(payload)
    if permission == ALLOW:
        out = {"permission": ALLOW}
    else:
        out = {
            "permission": permission,
            "user_message": "HPC Assistant guard: %s." % reason,
            "agent_message": (
                "The HPC Assistant project guard stopped this (%s). Use the hpc tools "
                "for the cluster, or ask the user." % reason
            ),
        }
    json.dump(out, sys.stdout)
    sys.stdout.write("\n")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
