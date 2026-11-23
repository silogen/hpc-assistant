-- Copyright Advanced Micro Devices, Inc.
--
-- SPDX-License-Identifier: MIT

-- HPC Assistant — Environment Modules (Lmod), Frontier (OLCF).
-- Load explicitly: module load hpc-assistant/1.0-frontier

-- Resolve install root regardless of Lmod version (myFileName() may be the .lua
-- file path or the module directory path).
local function find_repo_root(modpath)
    local root = modpath:match("^(.-)/modulefiles")
    if root and isFile(pathJoin(root, "scripts/hpc-assistant-init")) then
        return root
    end

    local p = modpath
    for _ = 1, 6 do
        if isFile(pathJoin(p, "scripts/hpc-assistant-init")) then
            return p
        end
        p = dirname(p)
    end

    return nil
end

local repo_root = find_repo_root(myFileName())
if not repo_root then
    LmodError(
        "HPC Assistant: cannot find install root (expected scripts/hpc-assistant-init). "
            .. "Modulefile location: "
            .. myFileName()
    )
end

whatis("Name: hpc-assistant")
whatis("Version: 1.0-frontier")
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
  cd /lustre/orion/<project>/scratch/$USER/myapp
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
        "  Run: cd /lustre/orion/<project>/scratch/$USER/<app> && hpc-assistant-init\n" ..
        "  (Frontier skills, local ChromaDB built by hpc-assistant-init, anthropic inference by default)\n"
    )
end
