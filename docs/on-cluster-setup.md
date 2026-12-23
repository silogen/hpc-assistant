# Running the agent on the login node

This is the on-cluster placement: the agent process itself runs on the HPC login node.
[Local mode](LOCAL-MODE.md) is the recommended alternative and the one we suggest for
wider use — on-cluster is the right choice when you need to work directly against data
that cannot leave the cluster.

All three paths below run from a clone of this repository:

```bash
git clone https://github.com/silogen/hpc-assistant.git $HOME/hpc-assistant
cd $HOME/hpc-assistant
```

They also assume the agent itself is already installed on the login node — none of them
installs it. Your site's README has the command: [LUMI](../sites/lumi/README.md),
[Frontier](../sites/frontier/README.md).

| Path | Use it when |
| ---- | ----------- |
| [Environment module](#option-a--environment-module) | The site installs this repository on a shared path. No wizard, no containers. |
| [Setup wizard](#option-b--setup-wizard) | First time, or you want non-default options. |
| [Manual setup](#option-c--manual-setup) | You would rather configure the files yourself. |

## Option A — Environment module

For LUMI, or any site that installs this repository under `/appl` or another shared
path, use the included **Lmod** module and init script instead of the full wizard. This
installs skills and copies the agent templates into your **project directory**; it does
not prompt for credentials or start containers.

```bash
module use $HOME/hpc-assistant/sites/lumi/modulefiles
module load hpc-assistant

cd ~/projects/myapp

# Default: whatever the site declares. On LUMI that is Aitta, and OpenCode
# talks to it directly — no proxy, no container.
hpc-assistant-init
export AITTA_TOKEN=your-token-here
opencode

# Or override it with the Anthropic API
hpc-assistant-init --inference anthropic
export ANTHROPIC_API_KEY=your-key-here
opencode

# Or point it at your own OpenAI-compatible endpoint
hpc-assistant-init --inference custom-openai \
  --api-base http://localhost:8000/v1 --model meta-llama/Llama-3.3-70B-Instruct
export CUSTOM_API_KEY=your-key-here   # skip if the endpoint ignores it
opencode
```

`hpc-assistant-init` prints which backend it chose and which token to export — trust that
line over this page if they ever disagree. The backend comes from the site's
`defaults.inference`, so it differs per cluster; `--inference` overrides it.

`hpc-assistant-init` uses the same logic as the wizard for skills and templates
(`configure_opencode_project` in `../setup/frameworks/opencode.sh`). By default it writes `AGENTS.md`,
`opencode.json` and `.opencode/skills/` under the project directory. Existing `AGENTS.md`
and `opencode.json` files are left unchanged unless you pass `--force`.

| Flag | Purpose |
| ---- | ------- |
| `--site NAME` | A site name under `sites/`, or a path to a site directory outside this repository. Defaults to `HPC_ASSISTANT_SITE`, which each site's module sets |
| `-d, --dir DIR` | Project directory (default: current directory) |
| `-f, --force` | Overwrite existing agent config files |
| `--framework opencode\|claude-code\|grok-build` | Agent framework (default: `opencode`) |
| `--inference anthropic\|aitta\|custom-openai` | Inference backend. Default: the site's `defaults.inference` — `aitta` on LUMI, `anthropic` on Frontier |
| `--api-base URL` | Base URL of your OpenAI-compatible endpoint (`custom-openai` only) |
| `--model ID` | Model id served by that endpoint (`custom-openai` only) |
| `--sif-path PATH` | Path to `aitta-proxy.sif` (claude-code + aitta/custom-openai only) |
| `--with-skill NAME` | Opt in to an optional skill (repeatable), e.g. `geak-optimization` |
| `--no-optional-skills` | Do not install optional skills (overrides a saved list) |
| `--no-save-config` | Skip writing `~/.config/hpc-assistant/config.env` |

> **Claude Code + Aitta:** OpenCode talks to Aitta directly, but Claude Code only speaks
> the Anthropic API, so it must go through the LiteLLM proxy (`aitta-proxy.sif`). For that
> combination run `hpc-assistant-init --framework claude-code --inference aitta --sif-path
> <…>/aitta-proxy.sif`, then use `../setup/setup.sh` for credentials and
> `../setup/launch.sh` to start the proxy — the module init alone does not start
> containers.

**GEAK via the module:** enable the skill with `hpc-assistant-init --with-skill
geak-optimization`. The skill (`skills/geak-optimization/`) covers building the GEAK
environment and submitting a kernel-optimization job. On Frontier, use the helpers in
`skills/geak-optimization/scripts/frontier/` and read `references/frontier.md` first.

**Frontier:** `module use .../sites/frontier/modulefiles && module load hpc-assistant`
then `hpc-assistant-init` installs
the Frontier skills and does not configure a knowledge-base server. The flags are the same
as on LUMI, but the default differs: Frontier declares `anthropic`, because Aitta is CSC's
service. Pass `--site lumi` to initialize a LUMI project from that module.

**For site operators:** install the tree under e.g. `/appl/local/laifs/hpc-assistant` and
register `modulefiles/` in the site module path. The module resolves `HPC_ASSISTANT_ROOT`
from the modulefile location automatically.

The module also sets `OPENCODE_EXPERIMENTAL_BACKGROUND_SUBAGENTS=true`, matching
`../setup/launch.sh`. That enables non-blocking background subagents and needs
OpenCode ≥ 1.14.51. Unload the module if you need it unset.

## Option B — Setup wizard

### 1. Pull container images

> Skip this step entirely if you are on LUMI using the default configuration (remote MCP +
> Aitta + OpenCode). No containers are needed for that path.

Images are published to the public Docker Hub repository
[`amdenterpriseai/hpc-assistant`](https://hub.docker.com/r/amdenterpriseai/hpc-assistant).
All images share that one repository and are distinguished by a tag prefix. No Docker Hub
login is required.

```bash
mkdir -p ~/.local/share/hpc-assistant/sif/
cd ~/.local/share/hpc-assistant/sif/

# Only needed for Aitta inference with Claude Code. OpenCode speaks the OpenAI API
# natively and connects to Aitta directly. See ../setup/dockerfiles/aitta-proxy.dockerfile.
singularity build aitta-proxy.sif docker://docker.io/amdenterpriseai/hpc-assistant:aitta-proxy-latest

# Only needed for the local-ChromaDB knowledge base. Skip both if you use a managed
# remote MCP, which is the default for LUMI.
singularity build build-db.sif docker://docker.io/amdenterpriseai/hpc-assistant:build-db-latest
singularity build chroma-mcp.sif docker://docker.io/amdenterpriseai/hpc-assistant:chroma-mcp-latest
```

### 2. Run setup on the login node

```bash
bash setup/setup.sh
```

The wizard will:

1. Ask you to select your HPC site. The menu lists the directories under `sites/`
   alphabetically, so a new site appears without editing the wizard. When the module has
   set `HPC_ASSISTANT_SITE`, that site is marked `(this cluster)` and Enter picks it
2. Ask for the agent framework (Claude Code, OpenCode, or Grok Build). This comes before
   the inference questions, because Grok Build uses the models selected in the app itself
   and has no credential or proxy to collect
3. Show that site's knowledge base and, unless the framework brings its own models, its
   inference defaults, and offer to accept them. Both come from its `site.conf`, so they
   differ per cluster: LUMI advertises its managed remote MCP and Aitta with
   `Qwen/Qwen3.6-27B`, Frontier a local ChromaDB and the Anthropic API
4. Accepting skips the knowledge-base and inference *menus*. It does not skip everything:
   you are still asked for the inference credential, when the framework uses one, and for
   optional skills. Grok Build skips the credential
5. If you decline, ask for the knowledge base and then the inference backend (Aitta,
   Anthropic, or your own OpenAI-compatible endpoint). Grok Build skips the inference
   question
6. Optionally enable GEAK (`geak-optimization`). This copies the skill; it does not
   install GEAK itself
7. Prompt for SIF paths where needed. Grok Build asks for none
8. (Local-ChromaDB only — Frontier's pinned backend) Clone the site documentation and
   build the knowledge base. LUMI skips this entirely, and so does Grok Build, which is
   not connected to that database
9. Start the services that path requires as Singularity instances — none for OpenCode +
   Aitta, which is LUMI's default path, and none for Grok Build
10. Install skills and configure MCP for the selected framework

### 3. Launch

Claude Code and OpenCode:

```bash
bash setup/launch.sh
```

The launch script checks that services are running, restarting them if needed — which also
handles a change of login node — and then starts the agent.

Grok Build is not started from the login node. Open the project folder in Grok Build over
Remote-SSH, and enable the servers from `.cursor/mcp.json` when Grok Build asks.

## Option C — Manual setup

The repository includes pre-filled templates for LUMI under `../setup/templates/`.

### 1. Copy the agent config template

**OpenCode:**

```bash
# Aitta inference (default for LUMI)
cp sites/lumi/opencode-aitta.json opencode.json

# Or the Anthropic API
cp sites/lumi/opencode-anthropic.json opencode.json
```

These are the files LUMI ships, the same ones `hpc-assistant-init` copies. The Aitta one
is pre-configured with the provider pointing at `https://aitta-api.csc.fi/openai/v1`, the
LUMI AI Factory MCP (`lumi-aif`) registered, and HPC-safe permission rules. It declares
several Aitta models and selects `aitta/Qwen/Qwen3.6-27B`, which is also what the wizard
sets. Edit `opencode.json` after copying if you need a different URL or model, or run
`hpc-assistant-init --render` to have it built from your answers instead.

A site other than LUMI ships its own files under `sites/<site>/`, or none at all — in
which case the installer renders them from `setup/templates/`.

**Your own OpenAI-compatible endpoint:**

```bash
cp setup/templates/opencode-custom.json opencode.json
```

Replace the `{{CUSTOM_API_BASE}}` and `{{CUSTOM_MODEL}}` placeholders with your endpoint
and model, and `"{{OC_MCP_BLOCK}}"` with an MCP block — e.g. the `lumi-aif` block from
`lumi-opencode-aitta.json` — or `{}` for no knowledge base. The API key is read from
`CUSTOM_API_KEY` in the environment.

**Claude Code:**

```bash
cp sites/lumi/system-prompt.md CLAUDE.md
claude mcp add --transport http lumi-aif https://lumi-aif-agents.2.rahtiapp.fi/mcp
```

### 2. Copy the system prompt

For OpenCode the system prompt path is declared inside `opencode.json` as
`"instructions": ["AGENTS.md"]`:

```bash
cp sites/lumi/system-prompt.md AGENTS.md
```

### 3. Install skills

```bash
# OpenCode — every skill the site declares
mkdir -p .opencode/skills
cp -r sites/lumi/skills/* .opencode/skills/

# Claude Code
mkdir -p .claude/skills
cp -r sites/lumi/skills/* .claude/skills/
```

### 4. Set your token and launch

**OpenCode + Aitta:**

```bash
export AITTA_TOKEN=your-token-here
opencode
```

**Anthropic API:**

```bash
export ANTHROPIC_API_KEY=your-key-here
opencode   # or: claude
```

**Claude Code + Aitta** needs the LiteLLM proxy from `aitta-proxy.sif`. The model is passed
with a `hosted_vllm/` prefix, which selects LiteLLM's OpenAI-compatible provider and is
stripped before the request reaches Aitta:

```bash
export AITTA_API_BASE=https://aitta-api.csc.fi/openai/v1
export AITTA_TOKEN=your-token-here
export LITELLM_MODEL=hosted_vllm/Qwen/Qwen3.6-27B
# `singularity` or `apptainer` — same subcommands.
singularity instance start \
  --env AITTA_API_BASE="$AITTA_API_BASE" \
  --env AITTA_TOKEN="$AITTA_TOKEN" \
  --env LITELLM_MODEL="$LITELLM_MODEL" \
  aitta-proxy.sif aitta-proxy
singularity exec \
  --env AITTA_API_BASE="$AITTA_API_BASE" \
  --env AITTA_TOKEN="$AITTA_TOKEN" \
  --env LITELLM_MODEL="$LITELLM_MODEL" \
  instance://aitta-proxy \
  litellm --config /app/config.yaml --host 0.0.0.0 --port 8001 &

# The proxy exposes the Aitta backend under the model name `aitta`
# (see ../setup/aitta-proxy/config.yaml).
export ANTHROPIC_BASE_URL=http://localhost:8001
export ANTHROPIC_API_KEY="$AITTA_TOKEN"
export ANTHROPIC_AUTH_TOKEN="$AITTA_TOKEN"
export ANTHROPIC_MODEL=aitta
export ANTHROPIC_SMALL_FAST_MODEL=aitta
claude
```

## Stopping services

```bash
source setup/config.sh
detect_container_runtime
stop_services
```

Or stop only what is actually running for your setup:

```bash
singularity instance stop aitta-proxy   # Aitta + Claude Code only
singularity instance stop chroma-mcp    # local-ChromaDB only
```

## Full teardown

```bash
bash setup/teardown.sh
```

Removes services, knowledge base, documentation clone, config, credentials and agent
framework integration, after prompting for confirmation. SIF images and agent binaries are
left in place.
