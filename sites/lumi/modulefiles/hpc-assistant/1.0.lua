-- Copyright Advanced Micro Devices, Inc.
--
-- SPDX-License-Identifier: MIT

-- HPC Assistant — Environment Modules (Lmod)
--
-- Exposes install root, PATH (hpc-assistant-init), and optional Singularity binds
-- for use with the LUMI AI Factory agent environment (lumi-aif-agents).
--
-- Typical usage on LUMI:
--   module use /path/to/hpc-assistant/sites/lumi/modulefiles
--   module load hpc-assistant
--   cd ~/projects/myapp && hpc-assistant-init
--   export AITTA_TOKEN=...                  # LUMI's default; or --inference anthropic
--   module load Local-LAIF lumi-aif-agents   # optional: containerized OpenCode
--   opencode

-- Resolve install root regardless of Lmod version (myFileName() may be the .lua
-- file path or the module directory path).
--
-- This modulefile now lives in sites/<site>/modulefiles/, so the path no longer ends
-- at the repo root when "/modulefiles" is trimmed — it ends at the site directory.
-- The walk upwards is what finds the root, and it has two more levels to climb than
-- it used to.
local function find_repo_root(modpath)
    -- The modulefile lives at <root>/sites/<site>/modulefiles/hpc-assistant/<ver>.lua,
    -- so match the whole shape rather than trimming and walking: Lmod's dirname does
    -- not chain the way a shell's does, and an earlier version that relied on it found
    -- nothing.
    local candidates = {
        modpath:match("^(.-)/sites/[^/]+/modulefiles"),
        modpath:match("^(.-)/modulefiles"),
    }
    for _, candidate in ipairs(candidates) do
        if candidate and isFile(pathJoin(candidate, "scripts/hpc-assistant-init")) then
            return candidate
        end
    end

    -- Last resort: walk up looking for the script. Covers a layout neither pattern
    -- anticipated.
    local p = modpath
    for _ = 1, 8 do
        if isFile(pathJoin(p, "scripts/hpc-assistant-init")) then
            return p
        end
        p = dirname(p)
    end

    return nil
end

-- A private site lives outside the repository (docs/private-sites.md), so no
-- amount of walking up from its modulefile reaches an install root. Honour an
-- explicit HPC_ASSISTANT_ROOT when the site centre sets one.
local repo_root = os.getenv("HPC_ASSISTANT_ROOT")
if repo_root and not isFile(pathJoin(repo_root, "scripts/hpc-assistant-init")) then
    repo_root = nil
end
repo_root = repo_root or find_repo_root(myFileName())
if not repo_root then
    LmodError(
        "HPC Assistant: cannot find install root (expected scripts/hpc-assistant-init). "
            .. "Set HPC_ASSISTANT_ROOT before loading if this site lives outside the "
            .. "repository. Modulefile location: "
            .. myFileName()
    )
end

help([[
The AMD HPC Assistant provides site-specific agent skills, OpenCode /
Claude Code configuration templates, and integration with the LUMI AI Factory
MCP knowledge base.

This module sets:
  HPC_ASSISTANT_ROOT                           Install root (skills, setup templates, init script)
  PATH                                         Adds scripts/ (hpc-assistant-init)
  OPENCODE_EXPERIMENTAL_BACKGROUND_SUBAGENTS   true (same as setup/launch.sh for OpenCode;
                                                enables non-blocking background subagents; requires OpenCode >= 1.14.51)

After loading, initialize a project directory:
  cd /path/to/your/project
  hpc-assistant-init
  export AITTA_TOKEN=<token>       # LUMI declares aitta as its default backend
  # or: hpc-assistant-init --inference anthropic && export ANTHROPIC_API_KEY=<key>
  # or: hpc-assistant-init --inference custom-openai --api-base <url> --model <id>
  #     export CUSTOM_API_KEY=<key>   # own OpenAI-compatible endpoint
  # Optional GEAK kernel-optimizer skill (not installed by default):
  #   hpc-assistant-init --with-skill geak-optimization

Optional: load the LUMI AI Factory agent environment for containerized OpenCode:
  module load Local-LAIF lumi-aif-agents

Slurm and other login-node tools are not available inside the default agent
container today; skills document LUMI workflows for when host or MCP access is
available.

More information:
  https://github.com/silogen/hpc-assistant
  https://docs.lumi-supercomputer.eu/laif/software/agent-infrastructure/
]])

setenv("HPC_ASSISTANT_ROOT", repo_root)

-- This is LUMI's modulefile, so it names LUMI. Previously no modulefile set this and
-- LUMI arrived from hpc-assistant-init's fallback, which meant "which site does this
-- module select" was answered in a different file for each site.
setenv("HPC_ASSISTANT_SITE", "LUMI")
prepend_path("PATH", pathJoin(repo_root, "scripts"))

-- Match setup/launch.sh when starting OpenCode: background subagents.
-- On OpenCode < 1.14.51 the flag is ignored; see launch.sh comments.
setenv("OPENCODE_EXPERIMENTAL_BACKGROUND_SUBAGENTS", "true")

-- Optional bind of the install tree when used with lumi-aif-agents / Singularity.
local existing_bind = os.getenv("SINGULARITY_BIND") or ""
-- This site's own skills. Each site owns every skill it installs, so there is no
-- shared top-level directory to bind.
local skills_bind = pathJoin(repo_root, "sites/lumi/skills")
if existing_bind == "" then
    setenv("SINGULARITY_BIND", skills_bind)
else
    setenv("SINGULARITY_BIND", existing_bind .. "," .. skills_bind)
end

if mode() == "load" then
    LmodMessage(
        "\n" ..
        "HPC Assistant loaded (" .. repo_root .. ")\n" ..
        "  Run: cd {project} && hpc-assistant-init\n" ..
        "  (hpc-assistant-init prints the next steps, including which token to set.)\n"
    )
end
