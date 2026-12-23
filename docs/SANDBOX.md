<!--
Copyright Advanced Micro Devices, Inc.

SPDX-License-Identifier: MIT
-->

# Sandboxing the HPC Assistant

In sandbox mode, OpenCode runs inside the sandbox you choose ([AXIS](https://github.com/ROCm/axis) or [MicroSandbox](https://github.com/microsandbox/microsandbox)). `hpc-mcp` stays on the host and serves a token-protected bridge on loopback (`127.0.0.1:8765`). The agent reaches the cluster only through that bridge.

You must choose the backend with `--sandbox-backend` or `SANDBOX_BACKEND` (`axis` or `microsandbox`). There is no OS default. Windows-native hosts are out of scope — use WSL.

## Setup

### 1. Install the backend and OpenCode

| Combination | Install |
| --- | --- |
| Linux + AXIS | `axis` on `PATH`; OpenCode at `~/.opencode/bin/opencode` |
| Linux + MicroSandbox | `msb` on `PATH`; OpenCode at `~/.opencode/bin/opencode` (setup stages a guest copy) |
| macOS + AXIS | `axis` on `PATH`; copy OpenCode outside `~` (Seatbelt cannot read home): `mkdir -p /Users/Shared/hpc-sandbox/bin && cp ~/.opencode/bin/opencode /Users/Shared/hpc-sandbox/bin/` |

**OpenCode 2.x is required for the AXIS sandbox.**  Upgrade with `curl -fsSL https://opencode.ai/v2/install | bash`.


### 2. Create the project and run setup

Same flag shape everywhere. Put the project **outside your home directory** for **macOS + AXIS** only (e.g. under `/Users/Shared/hpc-sandbox/`).

```bash
cd /path/to/myapp
~/hpc-assistant/scripts/hpc-assistant-local-setup --sandbox --sandbox-backend axis|microsandbox \
  --remote-host lumi \
  --remote-root /scratch/project_465000000/myuser/myapp \
  --account project_465000000
```

CLI `--sandbox-backend` wins over env `SANDBOX_BACKEND`. With `--force`, switching
 ackends leaves the other backend’s files in place. Helpers land on `PATH` via `~/.local/bin` (`export PATH="$HOME/.local/bin:$PATH"` if needed).

### 3. Sign in to the model provider

Once, into the sandbox HOME (guest does not see your host OpenCode auth):

| Combination | Command |
| --- | --- |
| Linux + AXIS | `HOME="$PWD/.hpc-assistant/home" ~/.opencode/bin/opencode auth login` |
| Linux + MicroSandbox | `HOME="$PWD/.hpc-assistant/home" ~/.local/share/opencode-bin/opencode auth login` |
| macOS + AXIS | `HOME="$PWD/.hpc-assistant/home" /Users/Shared/hpc-sandbox/bin/opencode auth login` |


For MicroSandbox you may instead `export ANTHROPIC_API_KEY` each session(`msb-sandbox` passes `-e`S when  set). For Aitta or a custom endpoint, put the key in `.hpc-assistant/api-key` instead of using `auth login`.

### 4. Launch each session

From the project directory:

```bash
hpc-mcp-sandbox &
axis-sandbox    # --sandbox-backend axis
# or
msb-sandbox     # --sandbox-backend microsandbox
```

### 5. Stop

Kill the bridge pid printed by `hpc-mcp-sandbox`. Push files with `./sync-to-remote.sh` from a normal terminal. If a port is left busy after a failed session: `axis-sandbox --clean` (AXIS), or `ss -ltnp  grep ':8765'` / `kill <pid>` (bridge).
