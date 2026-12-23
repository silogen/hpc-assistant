# HPC Assistant

> Agent-agnostic HPC Assistant for AMD GPU systems — site-specific skills, a RAG knowledge base, and an inference proxy for HPC login nodes.

The HPC Assistant brings safe, site-aware AI coding agents to HPC systems where direct LLM
API access and `pip install` are typically unavailable. It ships site-specific skills for
Slurm, quotas, AMD GPU profiling and energy measurement; a RAG knowledge base served over
MCP; and an Anthropic-to-OpenAI proxy so you can route through alternative backends such as
Aitta on LUMI. Skills are plain markdown that works with Claude Code, OpenCode and other
frameworks, and the target is AMD Instinct GPU workloads on systems such as LUMI and
Frontier.

## Features

- **RAG knowledge base** — a managed remote MCP (the
  [LUMI AI Factory MCP](https://docs.lumi-supercomputer.eu/laif/software/agent-infrastructure/#mcp-server)
  is the default on LUMI) or a local ChromaDB built from cloned HPC docs (the default on
  Frontier, from the OLCF Frontier User Guide)
- **Agent skills** — Slurm job management, resource and quota commands, GPU profiling with
  `rocprofv3`, energy profiling with Omnistat, and GPU frequency and power-cap experiments
  on Frontier
- **Runs where you want it** — on your own machine against the cluster over SSH, or on the
  login node itself
- **Agent-agnostic** — generic skill format; Claude Code and OpenCode supported, and a
  minimal Grok Build integration (the setup wizard, or `--framework grok-build`, with a
  local-mode guard hook), others addable
- **Login-node friendly** — no `pip install` required; Python dependencies run inside
  Singularity or Apptainer containers

## Supported HPC sites

| Site | Skills | Knowledge base | Documentation |
| ---- | ------ | -------------- | ------------- |
| LUMI | Profiling, Resource Management, Slurm Job Management, Energy Consumption Profiling | Remote MCP ([LUMI AI Factory](https://docs.lumi-supercomputer.eu/laif/software/agent-infrastructure/#mcp-server), default) **or** local ChromaDB | [LUMI User Guide](https://github.com/Lumi-supercomputer/lumi-userguide) |
| Frontier (OLCF) | Profiling, Resource Management, Slurm Job Management, Energy Consumption Profiling, Frequency and Power Capping | Local ChromaDB, built by `hpc-assistant-init` on first run | [Frontier User Guide](https://docs.olcf.ornl.gov/systems/frontier_user_guide.html) ([source](https://github.com/olcf/olcf-user-docs)) |

Frontier runs on the login node. Local mode is not permitted there and
`hpc-assistant-init --local --site frontier` refuses, naming the reason — it used to
succeed and write a configuration granting another cluster's paths.

## Quick start

**Install instructions live with the site**, because they differ by cluster: which paths
exist, whether local mode is permitted, what the knowledge base needs.

| Site | Install guide |
| --- | --- |
| LUMI | [sites/lumi/README.md](sites/lumi/README.md) — login node or local mode |
| Frontier (OLCF) | [sites/frontier/README.md](sites/frontier/README.md) — login node |

Running a cluster that is not listed? See
[docs/private-sites.md](docs/private-sites.md), which covers a site directory kept
outside this repository, and [adding a site](#adding-a-site) for one contributed here.

**Prerequisites**, wherever you install: an agent — [Claude Code](https://claude.com/claude-code)
or [OpenCode](https://opencode.ai) — an inference key, and Python 3.10+ on your own
machine if you use local mode.

Local mode can also run the agent inside a sandbox (AXIS or MicroSandbox) instead of
directly on your machine, with `hpc-mcp` staying on the host as the agent's only route to
the cluster. See [docs/SANDBOX.md](docs/SANDBOX.md).

### Skills only, no cluster setup

To install just the agent skills — no bridge, no containers, no knowledge base — use the
[`skills` CLI](https://github.com/vercel-labs/skills) via `npx` (needs
[Node.js](https://nodejs.org)):

```bash
npx skills add silogen/hpc-assistant
```

That prompts you to pick skills and a destination. To target one skill and framework
directly:

```bash
npx skills add silogen/hpc-assistant --skill profiling --agent opencode
```

This repository is also a Claude Code / Codex / Grok Build plugin marketplace. In Claude
Code:

```text
/plugin marketplace add silogen/hpc-assistant
/plugin install hpc-assistant-lumi@hpc-assistant
```

One plugin per cluster: `hpc-assistant-lumi` or `hpc-assistant-frontier`, installing that
site's skills. Grok Build reads `.cursor-plugin/marketplace.json`, which a team admin
imports as a marketplace from the Grok Build dashboard.

Either way installs `geak-optimization` too — same opt-in behavior as the full setup: it
only copies markdown, never the GEAK package itself.

## Adding a site

Copy the site that most resembles your cluster — `cp -r sites/lumi sites/mysite` — then
edit its skills, system prompt, README and `site.conf` for the new machine. Starting from
a site that works somewhere beats filling in a blank one: the job becomes subtraction and
correction rather than invention.

Hunt for the donor's specifics — its partition names, CLI tools and paths. A test checks
for the obvious half of that, by comparing each site's files against every other site's
declared partition, readable paths and login commands.

A cluster kept out of this repository works the same way, from a directory anywhere on
disk: [docs/private-sites.md](docs/private-sites.md).

## Skills

Skills live in `sites/<site>/skills/` as generic markdown: a `SKILL.md` with YAML
frontmatter and instructions, plus optional `references/`, `scripts/` and `templates/`. Setup copies them into `.opencode/skills/` or
`.claude/skills/`.

| Skill | Scope | Description |
| ----- | ----- | ----------- |
| `profiling` | Generic | AMD GPU profiling with rocprofv3 (tracing, counters, Perfetto), with LUMI and Frontier notes |
| `energy-profiling` | Generic | Energy consumption profiling with Omnistat, including Frontier's `omnistat-wrapper` module |
| `lumi-resource-management` | LUMI | Project quotas, billing units, storage allocations |
| `lumi-slurm-job-management` | LUMI | Slurm job submission, partitions, containers, Python/PyTorch jobs |
| `frontier-resource-management` | Frontier | Allocations, filesystem quota, and project access on OLCF Frontier |
| `frontier-slurm-job-management` | Frontier | Slurm jobs, partitions, Apptainer, and GPU binding on Frontier |
| `frontier-frequency-power-capping` | Frontier | GPU frequency and power-cap experiments on Frontier MI250X |
| `geak-optimization` | Generic (opt-in) | GEAK v4 GPU kernel optimizer; Frontier job helpers included; not copied unless enabled at setup |

`geak-optimization` is opt-in: the setup wizard asks before copying it, or add
`--with-skill geak-optimization` when you init a project. Local mode:

```bash
hpc-assistant-local-setup --with-skill geak-optimization \
  --remote-host lumi \
  --remote-root /scratch/project_465000000/myuser/myapp \
  --account project_465000000
```

On the login node:

```bash
hpc-assistant-init --with-skill geak-optimization
```

Enabling it copies the skill's instructions into the agent; it does not install GEAK
itself. Once enabled, ask the agent to use it — e.g. *"Use GEAK to optimize kernel.hip"* —
and it installs GEAK, builds the environment, and submits the optimization job.
On Frontier, the skill's `scripts/frontier/` helpers install GEAK v4 and submit the job;
read `sites/frontier/skills/geak-optimization/references/frontier.md` first (MI250X is not a validated
GEAK target).

Frontier is a site: `hpc-assistant-init --site FRONTIER` copies the Frontier skills
and, on first run, builds a local ChromaDB from the OLCF Frontier User Guide
(`systems/frontier_user_guide.rst` in
[olcf-user-docs](https://github.com/olcf/olcf-user-docs)). That needs `build-db.sif`
and `chroma-mcp.sif` under `~/.local/share/hpc-assistant/sif/`. OpenCode starts the
Chroma server from the image; there is no `chroma-mcp` instance to keep running.
`setup/setup.sh` is the interactive alternative, not a required second step.
Loading Frontier's `hpc-assistant` module sets `HPC_ASSISTANT_SITE`, which init uses
when `--site` is omitted. The inference flags are the same as on LUMI, but the
default differs: each site declares its own, and Frontier's is `anthropic` where
LUMI's is `aitta`.

To add a site: copy the site that most resembles your cluster — `cp -r sites/lumi
sites/mysite` — then edit its skills and `site.conf` for the new machine. Starting from a
site that works somewhere beats filling in a blank one; the job is subtraction and
correction rather than invention. Watch for the donor's specifics: its partition names,
its CLI tools, its paths.

## Documentation

| Document | Contents |
| -------- | -------- |
| [docs/LOCAL-MODE.md](docs/LOCAL-MODE.md) | Running the agent on your own machine: full setup, the policy file, current limitations |
| [docs/on-cluster-setup.md](docs/on-cluster-setup.md) | Login-node setup — environment module, wizard, manual — plus stopping services and teardown |
| [docs/backends.md](docs/backends.md) | Inference backends (Aitta, Anthropic, custom OpenAI-compatible), knowledge-base backends, framework support |
| [docs/safety.md](docs/safety.md) | Prompt-level rules, the OpenCode permission model, and what it cannot do |
| [docs/SANDBOX.md](docs/SANDBOX.md) | Sandboxing the agent: choose AXIS or MicroSandbox (`--sandbox-backend`) on macOS/Linux |
| [hpc-mcp/README.md](hpc-mcp/README.md) | The MCP bridge: tool reference and design |

Repository layout:

```text
sites/         One directory per cluster, holding everything about it:
                 site.conf, the files it ships, its modulefile, and its skills.
                 Each site owns every skill it installs, including its own copy
                 of one another site also has.
.claude-plugin/, .cursor-plugin/, .agents/plugins/
               Plugin + marketplace manifests (skills-only install)
setup/         setup.sh, launch.sh, teardown.sh, config.sh, frameworks/, templates/, dockerfiles/
scripts/       hpc-assistant-init, hpc-assistant-local-setup
hpc-mcp/       MCP bridge: bounded cluster tools over your own SSH connection
docs/          The documents listed above
```

Setup writes into *your project directory*, not the repository: `opencode.json` +
`AGENTS.md` + `.opencode/skills/` for OpenCode, `CLAUDE.md` + `.claude/skills/` for Claude
Code, `AGENTS.md` + `.cursor/skills/` + `.cursor/mcp.json` for Grok Build, and
`.hpc-assistant.json` — the policy boundary — in local mode.

## How it works

On the login node, the agent is an ordinary process with skills, a knowledge-base MCP and a
permission block.

In local mode it instead reaches the cluster through [`hpc-mcp`](hpc-mcp/), a small MCP
server on your machine that exposes cluster operations as bounded tools: scheduler commands
under their own names, `run_on_compute` for anything that computes, and depth-limited file
access. It refuses compute on the login node and recursive traversal of the parallel
filesystem, naming the alternative when it does. After a submit it reports the job id and
stops, checking the queue only when you ask. Your `.hpc-assistant.json` is the policy
boundary it enforces, and init additionally sets the agent harness to ask before every
`hpc` MCP tool (`permission.hpc_*` in `opencode.json`; Claude Code's equivalent in
`.claude/settings.json`). Files move by **rsync**: setup writes a `sync-to-remote.sh` into
the project, which dry-runs by default and never passes `--delete`.

Safety is enforced through the system prompt and, on OpenCode, a granular permission block
— `rm -rf` and administrative commands are denied, job submission and edits require
approval, and whole-tree walks like `du` are gated because every entry visited is a request
to a shared metadata server. The honest limits of that approach, and the full rule table,
are in [docs/safety.md](docs/safety.md).

### OS-Level Sandbox (Local Mode)

In local mode the operating system can enforce what the permission list can only ask
for. Choose a backend explicitly — there is no OS default:

```bash
hpc-assistant-local-setup --sandbox --sandbox-backend axis|microsandbox …
```

- **AXIS:** OpenCode under [AXIS](https://github.com/ROCm/axis); macOS denies home and
  `/Volumes`; Linux uses allowlist policies. Model provider, knowledge-base MCP, and
  `hpc-mcp` only through the AXIS proxy.
- **MicroSandbox:** OpenCode under MicroSandbox (`msb`); same host `hpc-mcp` HTTP+token
  bridge; guest URL `host.microsandbox.internal`. Experimental on macOS until smoke-tested.

The bridge stays outside the sandbox and checks a token, so raw `ssh`/`rsync` to the
cluster are impossible rather than merely gated. See
[docs/SANDBOX.md](docs/SANDBOX.md).

## Configuration

Stored in `~/.config/hpc-assistant/`:

| File | Contents |
| ---- | -------- |
| `config.env` | Site, framework, KB backend, paths, proxy host/port, custom endpoint URL and model |
| `credentials.env` | API keys and tokens (mode 600) |
| `logs/` | Service logs |

In local mode the per-project `.hpc-assistant.json` holds the remote host, the project root
and the bounds the assistant honours. For stopping services and full teardown, see
[docs/on-cluster-setup.md](docs/on-cluster-setup.md).


## Feedback

Questions and bug reports are welcome — please open a
[GitHub Issue](https://github.com/silogen/hpc-assistant/issues).

Report security vulnerabilities privately — see [SECURITY.md](SECURITY.md).

## Contact

For questions, issues, or contributions, please reach out to the maintainers:

- Sopiko Kurdadze — [@sopiko99](https://github.com/sopiko99)
- Albin Toft — [@albitoft-amd](https://github.com/albitoft-amd)

For questions or bug reports, please open a [GitHub Issue](https://github.com/silogen/hpc-assistant/issues).

Team ownership: [@silogen/hpc-assistant](https://github.com/orgs/silogen/teams/hpc-assistant).

See [CODEOWNERS](.github/CODEOWNERS) for the full ownership list.


## Open Source Compliance

This repository follows AMD's open-source software release requirements.
Compliance artifacts:

| File                                               | Purpose                                                     |
| -------------------------------------------------- | ----------------------------------------------------------- |
| [LICENSE.TXT](LICENSE.TXT)                         | License summary for AMD-authored and third-party components |
| [LICENSE](LICENSE)                                 | MIT license text for AMD-authored software                  |
| [THIRD-PARTY-NOTICES.txt](THIRD-PARTY-NOTICES.txt) | Third-party copyright and license notices                   |
| [SOURCE-MANIFEST.md](SOURCE-MANIFEST.md)           | AMD-authored sources and third-party component inventory    |

AMD-authored source files include SPDX license identifiers in their headers.
Container images distributed via Docker Hub, and the local-mode virtualenv
created by `hpc-assistant-local-setup`, include third-party components documented
in `THIRD-PARTY-NOTICES.txt`.

## License

AMD-authored software in this project is licensed under the
[MIT License](LICENSE). See [LICENSE.TXT](LICENSE.TXT) for the full license
summary including third-party components.