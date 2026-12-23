# Copyright Advanced Micro Devices, Inc.
#
# SPDX-License-Identifier: MIT

"""
Read and replace the JSON files the local-mode installer merges into.

json.dump into open(path, "w") truncates first, so running out of quota part-way leaves
half a file and no original. write() puts the text in a file beside the real one and
renames it over it. A symlink is followed rather than replaced, and a file the user made
read-only is still refused.

The copy is a new file, so only what write() carries over survives: the old file's
permission bits and its group, both set while the copy is readable by its owner alone (an
MCP config can hold tokens). The group decides who a 0640 file lets in, so a group this
user cannot give the copy stops the write. The new file belongs to this user, and its ACLs
are whatever a new file in that directory gets; the old file's are not carried over.

Imported by the python3 heredocs in setup/. They run as `python3 -I`, so the working
directory — the project, which the agent can write to — is not on sys.path, and each
appends $HPC_SETUP_DIR to the end of it, after the standard library, to find this file.
"""

import errno
import json
import os
import stat
import tempfile


def load_object(path):
    """The file's object, or {} when there is no file. Anything else stops the run."""
    if not os.path.exists(path):
        return {}
    with open(path, encoding="utf-8") as handle:
        loaded = json.load(handle)
    if not isinstance(loaded, dict):
        raise SystemExit("%s does not hold a JSON object" % path)
    return loaded


def write(path, data, ensure_ascii=True):
    real = os.path.realpath(path)
    group = None
    if os.path.exists(real):
        if not os.access(real, os.W_OK):
            raise PermissionError(errno.EACCES, os.strerror(errno.EACCES), path)
        status = os.stat(real)
        mode, group = stat.S_IMODE(status.st_mode), status.st_gid
    else:
        umask = os.umask(0)
        os.umask(umask)
        mode = 0o666 & ~umask
    # mkstemp creates the copy exclusively, readable by the owner alone.
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(real), prefix=os.path.basename(real) + ".tmp.")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            if group is not None and os.fstat(handle.fileno()).st_gid != group:
                try:
                    os.fchown(handle.fileno(), -1, group)
                except OSError as error:
                    raise PermissionError(
                        errno.EPERM, "cannot give the new file the old one's group %d" % group,
                        path) from error
            json.dump(data, handle, indent=2, ensure_ascii=ensure_ascii)
            handle.write("\n")
            os.fchmod(handle.fileno(), mode)
        os.replace(tmp, real)
    except BaseException:
        if os.path.lexists(tmp):
            os.unlink(tmp)
        raise
