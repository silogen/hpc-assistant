# HPC Assistant on Frontier

An AI coding agent that knows Frontier: its partitions and accounts, `rocprofv3` GPU
profiling, Omnistat energy profiling, frequency and power capping, and the OLCF Frontier
User Guide. It runs on a login node.

## Before you start

- An OLCF project with Frontier hours, and your account name.
- An Anthropic API key.
- `build-db.sif` and `chroma-mcp.sif`, which the first `hpc-assistant-init` uses to build
  the knowledge base. See [docs/backends.md](../../docs/backends.md).

**An agent**, installed on the login node. OpenCode is the default:

```bash
curl -fsSL https://opencode.ai/v2/install | bash
echo 'export PATH="$HOME/.opencode/bin:$PATH"' >> ~/.bashrc && source ~/.bashrc
```

Or [Claude Code](https://claude.com/claude-code):

```bash
curl -fsSL https://claude.ai/install.sh | bash
echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.bashrc && source ~/.bashrc
```

Both install into `$HOME/.local/bin` — that is `/ccs/home/$USER`, not Orion, which is
where a binary belongs. If the login node cannot reach the installer, fetch the release
on a machine that can and copy the binary across.

## Install

```bash
module use $HOME/hpc-assistant/sites/frontier/modulefiles
module load hpc-assistant

# Run from a project directory on Orion, not $HOME — the index is written beside it.
cd /lustre/orion/{project}/scratch/$USER/myapp
hpc-assistant-init

export ANTHROPIC_API_KEY=...
opencode
```

The module sets the site, so no `--site` flag is needed. The first run clones the Frontier
User Guide and builds a local ChromaDB index; later runs reuse it.

**Local mode is not available on Frontier.** The agent runs on the cluster.
`hpc-assistant-init --local --site frontier` is refused, naming the reason.

## Check it works

Ask the agent: *"What partition should I submit a single-node GPU job to, and what does a
minimal batch script look like?"*

It should read `frontier-slurm-job-management` and answer with `batch` and Frontier's
`#SBATCH` conventions. If it says `small-g`, it is answering from general knowledge or
from another cluster's documentation — report that, because it should not be possible.

## What you get

| | |
| --- | --- |
| Skills | `profiling`, `energy-profiling`, `frontier-resource-management`, `frontier-slurm-job-management`, `frontier-frequency-power-capping` |
| Optional | `geak-optimization` — add `--with-skill geak-optimization`; needs its own Anthropic key |
| Knowledge base | Local ChromaDB, built from the OLCF Frontier User Guide |
| Inference | Anthropic |
| Default partition | `batch` |

## Frontier specifics

**Omnistat is preinstalled.** Use the `omnistat-wrapper` module rather than building a
copy, and do not pass `--localjob` — that is another cluster's workaround.
`skills/energy-profiling/references/omnistat-frontier.md` has the procedure.

**Per-rank profiler output needs environment variables.** rocprofv3 substitutes `%j`
itself (confirmed on Frontier), but that's the job id, same for every rank — it can't
tell ranks apart. `scripts/profile_rank.py` builds per-rank paths instead.

**The container runtime is Apptainer.**

## Update and uninstall

```bash
cd /lustre/orion/{project}/scratch/$USER/myapp
hpc-assistant-init --force
bash $HPC_ASSISTANT_ROOT/setup/teardown.sh
```

## Troubleshooting

**`hpc-assistant-init` stops at the knowledge base.** It needs Singularity or Apptainer
and the two SIFs. Pull them first; see [docs/backends.md](../../docs/backends.md).

**A job is rejected for an unknown partition.** The agent proposed another cluster's
name. Point it at `frontier-slurm-job-management` and report it.

**The index is rebuilt every run.** The data directory is empty or unreadable — check the
path printed at the end of setup.

## For administrators

```bash
cp -r sites/frontier/modulefiles/hpc-assistant /sw/frontier/amdsw/modulefiles/
```

It sets `HPC_ASSISTANT_ROOT`, puts `hpc-assistant-init` on `PATH`, and sets
`HPC_ASSISTANT_SITE=FRONTIER` so users need no flag. It sets no `SINGULARITY_BIND`:
Frontier does not run the agent in a container.

Both sites' modules are now named `hpc-assistant`, distinguished by `MODULEPATH` rather
than by a version suffix. The old `hpc-assistant/1.0-frontier` no longer exists.

## Support

Frontier questions go to the [OLCF help desk](https://www.olcf.ornl.gov/for-users/).
Problems with the assistant itself belong in this repository's issue tracker.
