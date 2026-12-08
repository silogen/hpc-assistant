
## Sandboxed Session

This project runs inside a MicroSandbox microVM on the user's machine. The local-mode
rules still apply; where the two differ, these win.

- The cluster is reachable only through the tools of the `hpc` MCP server on the host.
  Raw `ssh`, `scp`, `sftp` and `rsync` from this guest are not the path to the cluster.
- You cannot push files. When the cluster copy needs updating, ask the user to run
  `./sync-to-remote.sh` and then `./sync-to-remote.sh --go` in their own terminal, and
  wait for them to confirm before submitting a job that depends on it.
- Prefer staying inside this project. Treat the host home directory as out of bounds
  even if a mount makes it visible: that is the sandbox working, not a fault to diagnose
  or work around.
