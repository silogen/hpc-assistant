<!--
Copyright Advanced Micro Devices, Inc.

SPDX-License-Identifier: MIT
-->

# Private sites

A cluster whose details should not be in a public repository. The site directory lives
anywhere on disk, and nothing about it reaches this repository.

Everything else is the same: a private site is a site directory like any other, and the
installer treats it identically.

## Create it

Copy the public site that most resembles your cluster, then edit.

```bash
cp -r /path/to/hpc-assistant/sites/lumi /opt/acme/sites/acme
```

The layout a site directory must have:

```
/opt/acme/sites/acme/
├── site.conf            required
├── system-prompt.md     required; file.system_prompt names it
├── README.md            for your own users
├── modulefiles/         optional; how your centre installs it
└── skills/              every skill this site installs
```

Edit, in this order:

1. **`site.conf`** — `name`, `display_name`, the skills kept, the scheduler's commands,
   the knowledge base, the preamble and partition, and whether local mode is permitted.
   Two keys exist for clusters that do not look like LUMI. `cluster.gpus_per_node = 0`
   stops the bridge adding `--gpus-per-node=1` to every job, for a site that requests GPUs
   by type (`--gres=gpu:<type>:N`) and says so in its skill; the agent then passes that
   per call. `local_mode.account_required = false` drops the "no --account given" warning
   at a site with no accounts. Neither is needed to match LUMI's behaviour: omitted, they
   leave it unchanged.
2. **The skills** — hunt for the donor's specifics: its partition names, its CLI tools,
   its paths. This is where a copied site goes wrong silently.
3. **`system-prompt.md`** — its filesystem advice names the donor's directories. Substituting
   a cluster name does not make that advice right.
4. **The modulefile**, if you ship one — it names the donor site in two places,
   `HPC_ASSISTANT_SITE` and the skills bind path.

## Use it

```bash
hpc-assistant-init --site /opt/acme/sites/acme
```

The rule is whether the value contains a `/`. With one it is a path, used as given;
without one it is a name looked up in this repository's `sites/`. To use a directory in
the current working directory, write `./acme` — the `./` is what makes it a path.

Set once instead:

```bash
export HPC_ASSISTANT_SITE=/opt/acme/sites/acme
hpc-assistant-init
```

A centre whose users should pass nothing sets that variable in its modulefile, shipped in
its own site directory.

## Validate without a pull request

```bash
bash -c '. /path/to/hpc-assistant/setup/site_config.sh
         read_site_config /opt/acme/sites/acme'
```

Silence means it loads. Otherwise the error names the file, the line and the problem.
Validation refuses an unknown key, a repeated single-valued key, a declared skill that is
not there, a knowledge base missing the keys its kind needs, a `remote_host` that is a
`user@hostname` rather than an alias, and a site that says local mode is unsupported while
describing how to use it.

An unknown key is an error rather than something ignored, because the failure this guards
against is an install that silently ends up with no skills because a key was misspelled.
Use the `x.` prefix for deliberate extensions.

## Upgrading the tool under an existing site

**There is no migration path yet.** If an upgrade adds a required key, validation refuses
your site and names the key, and the site stays refused until you add it. Pin the version
of this tool you install, and read the release notes for `site.conf` changes before
upgrading.

A `schema_version` key was reserved for this and carried by every site, but nothing ever
read it, so it promised a compatibility guarantee that did not exist. It has been removed
rather than left as decoration; versioning will come back when the behaviour behind it is
designed.

## The modulefile

If your centre installs through Lmod, ship one in your site directory and install it into
a tree your users already have. It should set `HPC_ASSISTANT_SITE` to your site's path, so
users pass no flag.

It must also set `HPC_ASSISTANT_ROOT` to the HPC Assistant checkout. The shipped
modulefile finds its root by walking up from its own location, which works inside the
repository and cannot work for a site kept outside it — there is no checkout above
`/opt/acme`. Set the variable before loading, or in the modulefile itself; it is
honoured when already set, and the load refuses with that name in the message when it
is not.

This is the only arrangement that works for a private site: a modulefile in the public
repository cannot bind skills under `/opt/acme`, and the installation root it computes is
not where your site lives.

**Upgrading from before site directories.** Modulefiles moved from `modulefiles/` at the
repository root into `sites/<site>/modulefiles/`, and the Frontier module lost its
version suffix — both sites' modules are now named `hpc-assistant`, told apart by
`MODULEPATH`. An existing `module use .../hpc-assistant/modulefiles` finds nothing and
`hpc-assistant/1.0-frontier` no longer exists; update both to
`module use .../hpc-assistant/sites/<site>/modulefiles`.

## Trust

**A site directory is code, not configuration.** `site.conf` is data and cannot execute —
it is parsed, never sourced, so a value containing `$(...)` stays literal. The rest of the
directory is not:

- skills ship executable scripts, and the agent runs them
- `preamble.command` entries are injected into dispatched scripts
- a modulefile is Lua loaded into every one of your users' shells

So whoever maintains a private site is trusted as a contributor to every one of its users'
environments. Review changes to it the way you would review code, and keep write access to
it as narrow as you keep write access to a repository.

What this does *not* give a site: the bridge loads no site-supplied Python. A site cannot
change how commands are validated, only what the agent is asked to run. The denylist, the
path bounds and the placement rules apply identically whatever a site declares.

## What a private site cannot do

- **Appear in the marketplace.** Plugin manifests describe directories inside this
  repository; yours is not one. Distribute it however you distribute internal software.
- **Ship a scheduler backend or a transport.** A site selects one by name from those the
  bridge has. Adding one means contributing it here.
