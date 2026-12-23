-- Copyright Advanced Micro Devices, Inc.
--
-- SPDX-License-Identifier: MIT

-- HPC Assistant — Environment Modules (Lmod), Frontier (OLCF).
-- Load with: module use /path/to/hpc-assistant/sites/frontier/modulefiles
--            module load hpc-assistant
--
-- Was hpc-assistant/1.0-frontier, when both sites' modulefiles shared one tree and
-- were told apart by a version suffix. Each site now has its own MODULEPATH, so the
-- version is plain 1.0 and the suffix is gone. Anyone with the old command in a job
-- script or a shell profile has to change it.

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

whatis("Name: hpc-assistant")
whatis("Version: 1.0")
whatis("Description: Site-aware AI coding agent skills and setup for OLCF Frontier")

help([[
The AMD HPC Assistant provides Frontier-specific agent skills and OpenCode /
Claude Code configuration templates.

This module sets:
  HPC_ASSISTANT_ROOT                           Install root (skills, setup templates, init script)
  HPC_ASSISTANT_SITE                           FRONTIER (default --site for hpc-assistant-init)
  PATH                                         Adds scripts/ (hpc-assistant-init)
  OPENCODE_EXPERIMENTAL_BACKGROUND_SUBAGENTS   true (same as setup/launch.sh for OpenCode;
                                                requires OpenCode >= 1.14.51)

After loading, initialize a project directory (on Orion, not $HOME):
  cd /lustre/orion/{project}/scratch/$USER/myapp
  hpc-assistant-init
  hpc-assistant-init --framework claude-code
  hpc-assistant-init --inference aitta
  hpc-assistant-init --with-skill geak-optimization

What init configures for Frontier:
  knowledge base   local ChromaDB of the OLCF Frontier User Guide
                   (systems/frontier_user_guide.rst). The first init clones it
                   and builds the index. Needs build-db.sif and chroma-mcp.sif.
                   OpenCode starts the container; no chroma-mcp instance
  inference        anthropic by default; aitta and custom-openai are the same
                   choices as on LUMI
  skills           profiling, energy-profiling, frontier-resource-management,
                   frontier-slurm-job-management, frontier-frequency-power-capping
                   geak-optimization is opt-in (--with-skill); Frontier job helpers
                   are in that skill under scripts/frontier/

Related Frontier modules used by the skills:
  module load rocm                                  # rocprofv3 (profiling)
  module use /sw/frontier/amdsw/modulefiles
  module load omnistat-wrapper                      # energy-profiling

Notes:
  * Run GPU work through Slurm (sbatch/srun) with an OLCF project account; login
    nodes have no GPUs.
  * GEAK is opt-in: hpc-assistant-init --with-skill geak-optimization.
    On Frontier, read skills/geak-optimization/references/frontier.md first:
    MI250X (gfx90a) is not a validated GEAK target.
  * Unload this module before initializing a project for another site.

More information:
  https://github.com/silogen/hpc-assistant
  https://docs.olcf.ornl.gov/systems/frontier_user_guide.html
]])

setenv("HPC_ASSISTANT_ROOT", repo_root)
setenv("HPC_ASSISTANT_SITE", "FRONTIER")
prepend_path("PATH", pathJoin(repo_root, "scripts"))

setenv("OPENCODE_EXPERIMENTAL_BACKGROUND_SUBAGENTS", "true")

if mode() == "load" then
    LmodMessage(
        "\n" ..
        "HPC Assistant (Frontier) loaded (" .. repo_root .. ")\n" ..
        "  Run: cd /lustre/orion/{project}/scratch/$USER/{app} && hpc-assistant-init\n" ..
        "  (Frontier skills, local ChromaDB built by hpc-assistant-init, anthropic inference by default)\n"
    )
end
