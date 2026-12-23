# HPC Assistant on LUMI

An AI coding agent that knows LUMI: its partitions and billing units, `rocprofv3` GPU
profiling, Omnistat energy profiling, and the LUMI AI Factory documentation. It runs
either on a login node or on your own machine with the cluster reached over your own SSH
connection.

## Before you start

- A LUMI project with GPU hours, and your account name (`project_4xxxxxxxx`). Check with
  `lumi-allocations`.
- An inference key — an Anthropic API key, or an Aitta token from CSC.
- For local mode only: Python 3.10+ on your own machine, and a `Host lumi` block in your
  `~/.ssh/config`.

**An agent.** Install it where the agent will run: on the login node for the on-cluster
path below, on your own machine for local mode. OpenCode is the default:

```bash
curl -fsSL https://opencode.ai/v2/install | bash
echo 'export PATH="$HOME/.opencode/bin:$PATH"' >> ~/.bashrc && source ~/.bashrc
```

Or [Claude Code](https://claude.com/claude-code):

```bash
curl -fsSL https://claude.ai/install.sh | bash
echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.bashrc && source ~/.bashrc
```

## Install

Two paths. Choose by **where the agent runs**, which is the fork that matters: on your own
machine it needs the bridge, on a login node it does not.

### On your own machine (local mode)

The agent runs locally and reaches LUMI over your own SSH connection, so it never holds a
credential. Run this in a local clone of your project, not on the cluster.

```bash
# 1. SSH multiplexing — without it every operation opens a new connection.
cat >> ~/.ssh/config <<'EOF'
Host lumi
    HostName lumi.csc.fi
    User <your-username>
    ControlMaster auto
    ControlPath ~/.ssh/cm-%r@%h:%p
    ControlPersist 10m
EOF
ssh lumi true          # confirm it works and prime the connection

# 2. Configure the project.
cd ~/projects/myapp
hpc-assistant-init --local \
  --remote-host lumi \
  --remote-root /scratch/<project>/$USER/myapp \
  --account <project>

# 3. Run your agent.
export ANTHROPIC_API_KEY=...
opencode
```

See [docs/LOCAL-MODE.md](../../docs/LOCAL-MODE.md) for what the bridge does and does not
permit.

### On a LUMI login node

```bash
module use $HOME/hpc-assistant/sites/lumi/modulefiles
module load hpc-assistant

cd ~/projects/myapp
hpc-assistant-init
export AITTA_TOKEN=...      # LUMI's default backend; see below for Anthropic
opencode
```

LUMI's declared default is Aitta, CSC's inference service, so a bare
`hpc-assistant-init` configures it and you export `AITTA_TOKEN`. The model is
`Qwen/Qwen3.6-27B`. To use the Anthropic API instead, add `--inference anthropic` and
export `ANTHROPIC_API_KEY`.

## Check it works

Ask the agent: *"Which partitions can I submit to, and what is my remaining allocation?"*

It should read `lumi-resource-management`, run `lumi-allocations`, and answer with your
real project figures. If it answers from general knowledge instead, the skills did not
install — check that `.opencode/skills/` or `.claude/skills/` exists in your project.

## What you get

| | |
| --- | --- |
| Skills | `profiling`, `energy-profiling`, `lumi-resource-management`, `lumi-slurm-job-management` |
| Optional | `geak-optimization` — add `--with-skill geak-optimization`; needs its own Anthropic key |
| Knowledge base | LUMI AI Factory MCP, maintained by CSC |
| Inference | Aitta by default (`defaults.inference` in `site.conf`), or Anthropic |
| Default partition | `small-g` |

## LUMI specifics

**Do not `pip install --user` on Lustre.** It creates enough small files to exhaust the
project's inode quota. Use the LUMI container wrapper; the energy and GEAK skills both
document this.

**Software belongs in `/projappl/$PROJECT`** — permanent and shared across nodes.
Job output belongs on `/scratch`.

**`squeue` is heavy at this scale.** Ask the agent for job status once rather than
polling; the skills tell it the same thing.

## Update and uninstall

```bash
cd ~/projects/myapp
hpc-assistant-init --force          # refresh skills and config after a repo update
bash $HPC_ASSISTANT_ROOT/setup/teardown.sh   # remove services and generated files
```

## Troubleshooting

**`ssh lumi` prompts every time.** `ControlPersist` is missing or the socket path is
wrong. `ssh -O check lumi` should report a live master.

**Omnistat reports no data and shuts down instantly.** The exporter could not start over
SSH between compute nodes. Pass `--localjob ${SLURM_JOB_ID}` to `--start` and
`--stopexporters`; `skills/energy-profiling/references/omnistat-lumi.md` has the detail.

**The agent proposes a partition that does not exist.** It is answering from general
knowledge. Point it at `lumi-slurm-job-management`.

## For administrators

Install the module into a tree your users already have:

```bash
cp -r sites/lumi/modulefiles/hpc-assistant /appl/local/modulefiles/
```

It sets `HPC_ASSISTANT_ROOT`, puts `hpc-assistant-init` on `PATH`, sets
`HPC_ASSISTANT_SITE=LUMI` so users need no `--site`, and binds this site's skills into the
LUMI AI Factory container.

## Support

LUMI questions go to the [LUMI service desk](https://lumi-supercomputer.eu/user-support/).
Problems with the assistant itself belong in this repository's issue tracker.
