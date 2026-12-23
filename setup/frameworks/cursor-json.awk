# Copyright Advanced Micro Devices, Inc.
#
# SPDX-License-Identifier: MIT
#
# Merge and trim the small JSON files Grok Build init writes.
#
# Login nodes may have no Python. The shapes here are the ones init and teardown
# actually edit: one object under mcpServers, the guard keys in hooks.json,
# sandbox.json and permissions.json, and the install record that says which of them
# init put there.
#
# The layout is json.dumps(..., indent=2)'s, but strings and numbers are written back
# exactly as they were read, escapes and all, so a file already in that layout comes
# back byte for byte apart from what was edited. Keys this script adds are escaped the
# way json.dumps(..., ensure_ascii=False) escapes them. Decoded strings are used only for
# comparing. A duplicate key keeps its first place and its last value, as in Python.
# Runs under gawk and mawk, in any locale.

function die(msg) {
  printf "cursor-json: %s\n", msg > "/dev/stderr"
  exit 1
}

function shell_quote(s) {
  gsub(/'/, "'\\''", s)
  return "'" s "'"
}

function test_path(flag, path) {
  return system("test " flag " " shell_quote(path)) == 0
}

function read_file(path,    line, data, rc) {
  if (!test_path("-f", path))
    die(path " is not a file")
  data = ""
  while ((rc = (getline line < path)) > 0)
    data = data line "\n"
  close(path)
  if (rc < 0)
    die("cannot read " path)
  return data
}

# A symlink is followed, so the rename in write_json replaces its target, not the link.
function real_path(path,    cmd, line, out, got) {
  cmd = "p=" shell_quote(path) "; n=0; while [ -L \"$p\" ] && [ $n -lt 40 ]; do" \
        " t=$(readlink \"$p\") || exit 1; case $t in /*) p=$t ;; *) p=$(dirname \"$p\")/$t ;; esac;" \
        " n=$((n + 1)); done; printf '%s\\n' \"$p\""
  # Every line: a newline in a path is legal, and reading one left a truncated path
  # naming a different file. printf adds exactly one, so rejoining returns the path.
  out = ""
  got = 0
  while ((cmd | getline line) > 0) {
    out = got ? out "\n" line : line
    got = 1
  }
  close(cmd)
  if (!got || out == "")
    die("could not resolve " path)
  return out
}

function delete_file(path) {
  if (system("rm -f " shell_quote(path)) != 0)
    die("could not remove " path)
}

function new_node(type,    id) {
  id = ++nid
  T[id] = type
  N[id] = 0
  return id
}

function skip_ws() {
  while (p <= n) {
    c = substr(src, p, 1)
    if (c != " " && c != "\t" && c != "\n" && c != "\r")
      return
    p++
  }
}

# Returns the decoded string and leaves the text between the quotes, as written, in RAW.
function parse_string(    s, c, e, start, cp, lo) {
  if (substr(src, p, 1) != "\"")
    die("expected a string")
  p++
  start = p
  s = ""
  while (p <= n) {
    c = substr(src, p, 1)
    p++
    if (c == "\"") {
      RAW = substr(src, start, p - 1 - start)
      return s
    }
    # Written back as read, so a raw one would make the output invalid JSON too.
    if (c < " ")
      die("control character in a string")
    if (c == "\\") {
      if (p > n)
        die("truncated escape")
      e = substr(src, p, 1)
      p++
      if (e == "\"" || e == "\\" || e == "/")
        s = s e
      else if (e == "n")
        s = s "\n"
      else if (e == "t")
        s = s "\t"
      else if (e == "r")
        s = s "\r"
      else if (e == "b")
        s = s "\b"
      else if (e == "f")
        s = s "\f"
      else if (e == "u") {
        cp = hex_escape()
        if (cp >= 55296 && cp < 56320 && substr(src, p, 2) == "\\u") {
          lo = hex_val(substr(src, p + 2, 4))
          if (lo >= 56320 && lo < 57344) {
            p += 6
            cp = 65536 + (cp - 55296) * 1024 + (lo - 56320)
          }
        }
        s = s utf8(cp)
      } else
        die("bad escape")
    } else
      s = s c
  }
  die("unterminated string")
}

function hex_val(h,    i, c, v, d) {
  v = 0
  for (i = 1; i <= length(h); i++) {
    c = substr(h, i, 1)
    if (c >= "0" && c <= "9")
      d = c - 0
    else if (c >= "a" && c <= "f")
      d = index("abcdef", c) + 9
    else if (c >= "A" && c <= "F")
      d = index("ABCDEF", c) + 9
    else
      die("bad unicode escape")
    v = v * 16 + d
  }
  return v
}

function hex_escape(    hex) {
  hex = substr(src, p, 4)
  if (length(hex) != 4)
    die("bad unicode escape")
  p += 4
  return hex_val(hex)
}

# In a UTF-8 locale gawk's %c takes a code point and writes its UTF-8 bytes; mawk, and
# gawk in the C locale, write one byte, so the encoding is spelt out for them.
function utf8(cp) {
  # An unpaired surrogate has no UTF-8 form; it compares as U+FFFD.
  if (cp >= 55296 && cp < 57344)
    cp = 65533
  if (cp < 128 || WIDE_CHARS)
    return sprintf("%c", cp)
  if (cp < 2048)
    return sprintf("%c%c", 192 + int(cp / 64), 128 + cp % 64)
  if (cp < 65536)
    return sprintf("%c%c%c", 224 + int(cp / 4096), 128 + int(cp / 64) % 64, 128 + cp % 64)
  return sprintf("%c%c%c%c", 240 + int(cp / 262144), 128 + int(cp / 4096) % 64,
                 128 + int(cp / 64) % 64, 128 + cp % 64)
}

function parse_number(    start, c) {
  start = p
  if (substr(src, p, 1) == "-")
    p++
  if (p > n || substr(src, p, 1) < "0" || substr(src, p, 1) > "9")
    die("bad number")
  if (substr(src, p, 1) == "0")
    p++
  else {
    while (p <= n) {
      c = substr(src, p, 1)
      if (c < "0" || c > "9")
        break
      p++
    }
  }
  if (substr(src, p, 1) == ".") {
    p++
    if (substr(src, p, 1) < "0" || substr(src, p, 1) > "9")
      die("bad number")
    while (p <= n) {
      c = substr(src, p, 1)
      if (c < "0" || c > "9")
        break
      p++
    }
  }
  c = substr(src, p, 1)
  if (c == "e" || c == "E") {
    p++
    c = substr(src, p, 1)
    if (c == "+" || c == "-")
      p++
    if (substr(src, p, 1) < "0" || substr(src, p, 1) > "9")
      die("bad number")
    while (p <= n) {
      c = substr(src, p, 1)
      if (c < "0" || c > "9")
        break
      p++
    }
  }
  return substr(src, start, p - start)
}

function parse_literal(word,    wlen) {
  wlen = length(word)
  if (substr(src, p, wlen) != word)
    die("expected " word)
  c = substr(src, p + wlen, 1)
  if (c ~ /[A-Za-z0-9_]/)
    die("expected " word)
  p += wlen
  return word
}

function parse_value(    id, c) {
  skip_ws()
  if (p > n)
    die("unexpected end of JSON")
  c = substr(src, p, 1)
  if (c == "{")
    return parse_object()
  if (c == "[")
    return parse_array()
  if (c == "\"") {
    id = new_node("string")
    S[id] = parse_string()
    R[id] = RAW
    return id
  }
  if (c == "-" || (c >= "0" && c <= "9")) {
    id = new_node("number")
    S[id] = parse_number()
    return id
  }
  if (c == "t" || c == "f") {
    id = new_node("bool")
    S[id] = (c == "t" ? parse_literal("true") : parse_literal("false"))
    return id
  }
  if (c == "n") {
    id = new_node("null")
    S[id] = parse_literal("null")
    return id
  }
  die("unexpected character in JSON")
}

function parse_object(    id, key, raw, val) {
  id = new_node("object")
  p++
  skip_ws()
  if (substr(src, p, 1) == "}") {
    p++
    return id
  }
  while (1) {
    skip_ws()
    key = parse_string()
    raw = RAW
    skip_ws()
    if (substr(src, p, 1) != ":")
      die("expected :")
    p++
    val = parse_value()
    obj_put(id, key, raw, val)
    skip_ws()
    if (substr(src, p, 1) == ",") {
      p++
      continue
    }
    if (substr(src, p, 1) == "}") {
      p++
      return id
    }
    die("expected , or }")
  }
}

function parse_array(    id, val) {
  id = new_node("array")
  p++
  skip_ws()
  if (substr(src, p, 1) == "]") {
    p++
    return id
  }
  while (1) {
    val = parse_value()
    N[id]++
    C[id, N[id]] = val
    skip_ws()
    if (substr(src, p, 1) == ",") {
      p++
      continue
    }
    if (substr(src, p, 1) == "]") {
      p++
      return id
    }
    die("expected , or ]")
  }
}

function parse_text(text,    id) {
  src = text
  n = length(text)
  p = 1
  id = parse_value()
  skip_ws()
  if (p <= n)
    die("trailing data after JSON")
  return id
}

function obj_find(id, key,    i) {
  for (i = 1; i <= N[id]; i++)
    if (K[id, i] == key)
      return i
  return 0
}

function obj_get(id, key,    i) {
  i = obj_find(id, key)
  if (i == 0)
    return 0
  return C[id, i]
}

# KR holds each key as it is written out; K holds it decoded, for obj_find.
function obj_put(id, key, raw, child,    i) {
  i = obj_find(id, key)
  if (i > 0) {
    C[id, i] = child
    return
  }
  N[id]++
  K[id, N[id]] = key
  KR[id, N[id]] = raw
  C[id, N[id]] = child
}

function obj_set(id, key, child) {
  obj_put(id, key, json_escape(key), child)
}

function obj_del_at(id, i,    j) {
  for (j = i; j < N[id]; j++) {
    K[id, j] = K[id, j + 1]
    KR[id, j] = KR[id, j + 1]
    C[id, j] = C[id, j + 1]
  }
  delete K[id, N[id]]
  delete KR[id, N[id]]
  delete C[id, N[id]]
  N[id]--
}

function obj_del(id, key,    i) {
  i = obj_find(id, key)
  if (i == 0)
    return 0
  obj_del_at(id, i)
  return 1
}

function indent_of(level,    s, i) {
  s = ""
  for (i = 0; i < level; i++)
    s = s "  "
  return s
}

function json_escape(s,    i, c, o) {
  o = ""
  for (i = 1; i <= length(s); i++) {
    c = substr(s, i, 1)
    if (c == "\\")
      o = o "\\\\"
    else if (c == "\"")
      o = o "\\\""
    else if (c in CONTROL_ESCAPE)
      o = o CONTROL_ESCAPE[c]
    else
      o = o c
  }
  return o
}

function dump(id, level,    i, out, pad, inner) {
  if (T[id] == "string")
    return "\"" ((id in R) ? R[id] : json_escape(S[id])) "\""
  if (T[id] == "number" || T[id] == "bool" || T[id] == "null")
    return S[id]
  if (T[id] == "array") {
    if (N[id] == 0)
      return "[]"
    pad = indent_of(level)
    inner = indent_of(level + 1)
    out = "[\n"
    for (i = 1; i <= N[id]; i++) {
      if (i > 1)
        out = out ",\n"
      out = out inner dump(C[id, i], level + 1)
    }
    return out "\n" pad "]"
  }
  if (T[id] == "object") {
    if (N[id] == 0)
      return "{}"
    pad = indent_of(level)
    inner = indent_of(level + 1)
    out = "{\n"
    for (i = 1; i <= N[id]; i++) {
      if (i > 1)
        out = out ",\n"
      out = out inner "\"" KR[id, i] "\": " dump(C[id, i], level + 1)
    }
    return out "\n" pad "}"
  }
  die("cannot format JSON value")
}

# Writing in place would truncate first, so a full quota would leave half a file and no
# original. The text goes to a copy beside it; cp -p gives the copy the file's mode, since
# mcp.json can hold tokens. The shell writes the copy so that it can remove it on a write
# error: gawk and mawk both exit on one before this script could. The rename stays here,
# after close() has confirmed the whole text arrived, because the shell's cat cannot tell
# the end of the text from an awk killed part-way. Such a kill, or a SIGKILL to the shell,
# leaves <file>.tmp.<pid>.<n> and the file as it was.
#
# The copy is created with noclobber and used only if it is a regular file: cp and cat
# follow a symlink, and one waiting at the temp name took the file's contents and then
# its place. This covers the name being taken beforehand, not an unlink between cp and
# cat, which a shell cannot hold a descriptor across.
function write_json(path, id,    target, tmp, pid, cmd) {
  target = real_path(path)
  if (test_path("-e", target) && !test_path("-w", target))
    die(path " is not writable")
  cmd = "echo $PPID"
  cmd | getline pid
  close(cmd)
  tmp = target ".tmp." pid "." int(rand() * 1000000)
  cmd = "f=" shell_quote(target) "; t=" shell_quote(tmp) "; trap 'rm -f \"$t\"; exit 1' HUP INT TERM;" \
        " (set -C; : > \"$t\") 2>/dev/null || exit 1;" \
        " { [ -f \"$t\" ] && [ ! -L \"$t\" ]; } || { rm -f \"$t\"; exit 1; };" \
        " { [ ! -e \"$f\" ] || cp -p \"$f\" \"$t\"; } && cat > \"$t\" || { rm -f \"$t\"; exit 1; }"
  printf "%s\n", dump(id, 0) | cmd
  if (close(cmd) != 0)
    die("could not write " path)
  if (system("mv -f " shell_quote(tmp) " " shell_quote(target)) != 0) {
    system("rm -f " shell_quote(tmp))
    die("could not write " path)
  }
}

# 0 when the file is missing. Anything else that is not a JSON object stops the run
# rather than being replaced or skipped.
function load_object(path,    data, id) {
  if (!test_path("-e", path))
    return 0
  data = read_file(path)
  if (data == "")
    die(path " is empty")
  id = parse_text(data)
  if (T[id] != "object")
    die(path " does not hold a JSON object")
  return id
}

function starts_with(s, prefix) {
  return substr(s, 1, length(prefix)) == prefix
}

function split_words(s, out,    i, n, m) {
  gsub(/[ \t\r\n]+/, " ", s)
  n = split(s, TMPW, " ")
  m = 0
  for (i = 1; i <= n; i++) {
    if (TMPW[i] != "")
      out[++m] = TMPW[i]
  }
  return m
}

function mcp_put(path, server, entry_text,    root, servers, entry) {
  root = load_object(path)
  if (!root)
    root = new_node("object")
  servers = obj_get(root, "mcpServers")
  if (!servers) {
    servers = new_node("object")
    obj_set(root, "mcpServers", servers)
  } else if (T[servers] != "object")
    die(path ": mcpServers is not a JSON object")
  entry = parse_text(entry_text)
  obj_set(servers, server, entry)
  write_json(path, root)
}

# Drops the servers named in CURSOR_JSON_NAMES, which teardown takes from the install
# record. A file none of them is in is left as it is.
function mcp_drop(path,    root, servers, names, i, nnames, other, removed, gone) {
  root = load_object(path)
  if (!root)
    return
  servers = obj_get(root, "mcpServers")
  if (!servers || T[servers] != "object")
    return
  removed = 0
  nnames = split_words(ENVIRON["CURSOR_JSON_NAMES"], names)
  for (i = 1; i <= nnames; i++)
    if (obj_del(servers, names[i]))
      gone[++removed] = names[i]
  if (!removed)
    return
  other = 0
  for (i = 1; i <= N[root]; i++) {
    if (K[root, i] != "mcpServers")
      other = 1
  }
  # write_json and delete_file stop the run on failure, so nothing below is said for a
  # change that did not happen.
  if (N[servers] == 0 && !other)
    delete_file(path)
  else
    write_json(path, root)
  for (i = 1; i <= removed; i++)
    printf "  Removed the %s server from .cursor/mcp.json\n", gone[i]
}

function mcp_names(path,    root, servers, i) {
  root = load_object(path)
  if (!root)
    return
  servers = obj_get(root, "mcpServers")
  if (!servers || T[servers] != "object")
    return
  for (i = 1; i <= N[servers]; i++)
    if (K[servers, i] !~ /[ \t\r\n]/)
      print K[servers, i]
}

# What an install leaves that marks itself as the installer's, record or not: guard entries
# in hooks.json and instructions that start with the prefix in permissions.json.
function guard_traces(hooks_path, permissions_path, prefix,    root, hooks, i, auto, items) {
  root = load_object(hooks_path)
  hooks = root ? obj_get(root, "hooks") : 0
  if (hooks && T[hooks] == "object") {
    for (i = 1; i <= N[hooks]; i++) {
      if (T[C[hooks, i]] == "array" && N[filter_guard_commands(C[hooks, i])] < N[C[hooks, i]]) {
        print "hook entries"
        break
      }
    }
  }
  root = load_object(permissions_path)
  auto = root ? obj_get(root, "autoRun") : 0
  items = (auto && T[auto] == "object") ? obj_get(auto, "block_instructions") : 0
  if (prefix != "" && items && T[items] == "array") {
    for (i = 1; i <= N[items]; i++) {
      if (T[C[items, i]] == "string" && starts_with(S[C[items, i]], prefix)) {
        print "instructions"
        break
      }
    }
  }
}

# The install record: lists of what init put into .cursor, by kind.
# record_add appends names; record_drop forgets a disabled skill; record_list prints.
function record_add(path, key,    root, list, names, nnames, i, j, found, item, changed) {
  root = load_object(path)
  changed = !root
  if (!root)
    root = new_node("object")
  list = obj_get(root, key)
  if (!list) {
    list = new_node("array")
    obj_set(root, key, list)
    changed = 1
  } else if (T[list] != "array")
    die(path ": " key " is not a list")
  nnames = split_words(ENVIRON["CURSOR_JSON_NAMES"], names)
  for (i = 1; i <= nnames; i++) {
    found = 0
    for (j = 1; j <= N[list]; j++)
      if (T[C[list, j]] == "string" && S[C[list, j]] == names[i])
        found = 1
    if (!found) {
      item = new_node("string")
      S[item] = names[i]
      N[list]++
      C[list, N[list]] = item
      changed = 1
    }
  }
  if (changed)
    write_json(path, root)
}

function record_drop(path, key, value,    root, list, i, item, kept) {
  root = load_object(path)
  list = root ? obj_get(root, key) : 0
  if (!list)
    return
  if (T[list] != "array")
    die(path ": " key " is not a list")
  kept = new_node("array")
  for (i = 1; i <= N[list]; i++) {
    item = C[list, i]
    if (T[item] != "string" || S[item] != value)
      C[kept, ++N[kept]] = item
  }
  if (N[kept] < N[list]) {
    obj_set(root, key, kept)
    write_json(path, root)
  }
}

function record_list(path, key,    root, list, i, item) {
  root = load_object(path)
  if (!root)
    return
  list = obj_get(root, key)
  if (!list)
    return
  if (T[list] != "array")
    die(path ": " key " is not a list")
  for (i = 1; i <= N[list]; i++) {
    item = C[list, i]
    if (T[item] == "string" && S[item] != "" && S[item] !~ /[ \t\r\n]/)
      print S[item]
  }
}

function filter_guard_commands(arr,    kept, i, child, cmdid, cmd) {
  kept = new_node("array")
  for (i = 1; i <= N[arr]; i++) {
    child = C[arr, i]
    cmd = ""
    if (T[child] == "object") {
      cmdid = obj_get(child, "command")
      if (cmdid && T[cmdid] == "string")
        cmd = S[cmdid]
    }
    if (index(cmd, "hpc-guard.py") == 0) {
      N[kept]++
      C[kept, N[kept]] = child
    }
  }
  return kept
}

# Drops the keys marked in EMPTIED, the arrays the guard's removal left empty. An array
# the user left empty stays.
function drop_emptied_arrays(id,    i, j) {
  j = 0
  for (i = 1; i <= N[id]; i++) {
    if ((id, i) in EMPTIED)
      continue
    j++
    TMPK[j] = K[id, i]
    TMPKR[j] = KR[id, i]
    TMPC[j] = C[id, i]
  }
  for (i = 1; i <= N[id]; i++) {
    delete K[id, i]
    delete KR[id, i]
    delete C[id, i]
  }
  N[id] = j
  for (i = 1; i <= j; i++) {
    K[id, i] = TMPK[i]
    KR[id, i] = TMPKR[i]
    C[id, i] = TMPC[i]
  }
}

function only_version(id,    i) {
  for (i = 1; i <= N[id]; i++)
    if (K[id, i] != "version")
      return 0
  return 1
}

# Each strip_ function changes its file only when it finds something init put there, and
# says so only then: teardown runs for every framework, and .cursor/ may be the user's own.
function strip_hooks(path,    root, hooks, i, before, removed) {
  root = load_object(path)
  if (!root)
    return
  hooks = obj_get(root, "hooks")
  if (!hooks || T[hooks] != "object")
    return
  removed = 0
  for (i = 1; i <= N[hooks]; i++) {
    if (T[C[hooks, i]] != "array")
      continue
    before = N[C[hooks, i]]
    C[hooks, i] = filter_guard_commands(C[hooks, i])
    removed += before - N[C[hooks, i]]
    if (before > 0 && N[C[hooks, i]] == 0)
      EMPTIED[hooks, i] = 1
  }
  if (!removed)
    return
  drop_emptied_arrays(hooks)
  if (N[hooks] == 0)
    obj_del(root, "hooks")
  if (only_version(root))
    delete_file(path)
  else
    write_json(path, root)
  printf "  Removed the guard from .cursor/hooks.json\n"
}

# Only the keys the install record says init added (CURSOR_JSON_KEYS), and only while
# they still hold the value init gave them. A user's own file can hold the same values.
function strip_sandbox(path,    root, pol, val, keys, nkeys, i, added, removed) {
  root = load_object(path)
  if (!root)
    return
  nkeys = split_words(ENVIRON["CURSOR_JSON_KEYS"], keys)
  for (i = 1; i <= nkeys; i++)
    added[keys[i]] = 1
  removed = 0
  val = obj_get(root, "readBoundary")
  if (("readBoundary" in added) && val && T[val] == "string" && S[val] == "workspace") {
    obj_del(root, "readBoundary")
    removed++
  }
  pol = obj_get(root, "networkPolicy")
  if (pol && T[pol] == "object") {
    val = obj_get(pol, "default")
    if (("networkPolicy.default" in added) && val && T[val] == "string" && S[val] == "deny") {
      obj_del(pol, "default")
      removed++
    }
    if (("networkPolicy" in added) && N[pol] == 0) {
      obj_del(root, "networkPolicy")
      removed++
    }
  }
  if (!removed)
    return
  if (N[root] == 0)
    delete_file(path)
  else
    write_json(path, root)
  printf "  Removed the guard settings from .cursor/sandbox.json\n"
}

function strip_permissions(path, prefix,    root, auto, items, kept, i, item) {
  root = load_object(path)
  if (!root)
    return
  auto = obj_get(root, "autoRun")
  if (!auto || T[auto] != "object")
    return
  items = obj_get(auto, "block_instructions")
  if (!items || T[items] != "array")
    return
  kept = new_node("array")
  for (i = 1; i <= N[items]; i++) {
    item = C[items, i]
    if (T[item] == "string" && starts_with(S[item], prefix))
      continue
    N[kept]++
    C[kept, N[kept]] = item
  }
  if (N[kept] == N[items])
    return
  if (N[kept] == 0)
    obj_del(auto, "block_instructions")
  else
    obj_set(auto, "block_instructions", kept)
  if (N[auto] == 0)
    obj_del(root, "autoRun")
  if (N[root] == 0)
    delete_file(path)
  else
    write_json(path, root)
  printf "  Removed the guard instructions from .cursor/permissions.json\n"
}

BEGIN {
  # Seeded from the clock, so the temp name write_json picks is not the same sequence
  # on every run. It guards against a name being waiting, not against an attacker who
  # can watch the directory.
  srand()
  # One character in a UTF-8 locale under gawk; two bytes otherwise.
  WIDE_CHARS = (length("\303\274") == 1)
  for (i = 0; i < 32; i++)
    CONTROL_ESCAPE[sprintf("%c", i)] = sprintf("\\u%04x", i)
  CONTROL_ESCAPE["\b"] = "\\b"
  CONTROL_ESCAPE["\f"] = "\\f"
  CONTROL_ESCAPE["\n"] = "\\n"
  CONTROL_ESCAPE["\r"] = "\\r"
  CONTROL_ESCAPE["\t"] = "\\t"

  if (op == "mcp_put") {
    if (ARGC < 2)
      die("mcp_put needs a path")
    if (ENVIRON["CURSOR_JSON_ENTRY"] == "")
      die("mcp_put needs an entry")
    mcp_put(ARGV[1], name, ENVIRON["CURSOR_JSON_ENTRY"])
  } else if (op == "mcp_drop") {
    if (ARGC < 2)
      die("mcp_drop needs a path")
    mcp_drop(ARGV[1])
  } else if (op == "guard_strip") {
    if (ARGC < 4)
      die("guard_strip needs hooks, sandbox and permissions paths")
    strip_hooks(ARGV[1])
    strip_sandbox(ARGV[2])
    strip_permissions(ARGV[3], ENVIRON["CURSOR_JSON_PREFIX"])
  } else if (op == "mcp_names") {
    if (ARGC < 2)
      die("mcp_names needs a path")
    mcp_names(ARGV[1])
  } else if (op == "guard_traces") {
    if (ARGC < 3)
      die("guard_traces needs hooks and permissions paths")
    guard_traces(ARGV[1], ARGV[2], ENVIRON["CURSOR_JSON_PREFIX"])
  } else if (op == "record_add" || op == "record_drop" || op == "record_list") {
    if (ARGC < 2 || name == "")
      die(op " needs a path and a list name")
    if (op == "record_add")
      record_add(ARGV[1], name)
    else if (op == "record_drop")
      record_drop(ARGV[1], name, ENVIRON["CURSOR_JSON_NAMES"])
    else
      record_list(ARGV[1], name)
  } else
    die("unknown op " op)
  ARGC = 1
}
