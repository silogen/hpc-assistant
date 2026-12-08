
## Sandboxed Session

This project runs inside an AXIS sandbox on the user's machine. The local-mode rules
still apply; where the two differ, these win.

- The network is closed except for the model provider, the knowledge-base MCP server and
  the `hpc` bridge. Package installs, `curl`, `git fetch` and similar fail by design: say
  what you need and let the user fetch it outside the sandbox.
- The cluster is reachable only through the tools of the `hpc` MCP server. Raw `ssh`,
  `scp`, `sftp` and `rsync` cannot connect from here.
- You cannot push files. When the cluster copy needs updating, ask the user to run
  `./sync-to-remote.sh` and then `./sync-to-remote.sh --go` in their own terminal, and
  wait for them to confirm before submitting a job that depends on it.
- Nothing outside this project is readable, the user's home directory included. That is
  the sandbox working, not a fault to diagnose or work around.
