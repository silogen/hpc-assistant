---
name: energy-profiling
description: Use when profiling GPU job energy or power consumption on AMD systems with Omnistat. Handles Omnistat/VictoriaMetrics setup, Slurm job instrumentation, report-card interpretation, and troubleshooting. Covers Frontier. Do NOT use for rocprofv3 kernel/API performance profiling.
---

# Energy profiling with Omnistat

`Omnistat` is a lightweight power/energy sampling daemon for AMD GPU systems. It periodically samples per-GPU (per-GCD) telemetry — utilization, memory use, temperature, power, and accumulated energy — stores it in a local [VictoriaMetrics](https://victoriametrics.com/) time-series database, and prints a per-job **report card** (energy in kWh) at the end of a Slurm job.

This is distinct from the `profiling` skill: `rocprofv3` profiles **kernel/API performance** (what runs fast), while Omnistat measures **energy and power over a job's lifetime** (what costs energy). Use `rocprofv3` to optimize kernels; use Omnistat to quantify and compare the energy cost of whole jobs and configurations.

The procedure for this cluster — module, storage, MI250X energy accounting and the helper scripts — is in [references/omnistat-frontier.md](references/omnistat-frontier.md).

## Setup

The procedure for this cluster — module, storage, MI250X energy accounting and the
helper scripts — is in [references/omnistat-frontier.md](references/omnistat-frontier.md).
Follow it rather than a generic recipe.

Omnistat is preinstalled here: use the `omnistat-wrapper` module rather than building
your own copy.

## Using Omnistat in a Slurm job

```bash
module load omnistat-wrapper      # preinstalled; see references/omnistat-frontier.md

# At the start of the job — start VictoriaMetrics + local exporter.
# The samplerate flag --interval 10 samples every 10 seconds.
# Frontier does not use --localjob; see references/omnistat-frontier.md.
omnistat-usermode --start --interval 10

# ... your srun / apptainer commands here ...

# At the end of the job — stop exporters, print report card, stop VictoriaMetrics
omnistat-usermode --stopexporters
omnistat-query    --job ${SLURM_JOB_ID} --interval 10
omnistat-usermode --stopserver

# Archive the time-series DB so it isn't overwritten by the next job
mv data_prom data_prom_${SLURM_JOB_ID}
```

## Reading the report card

At job end Omnistat prints a per-GPU summary:

```
----------------------------------------------------------------------
Omnistat Report Card for Job Id: 18830188
----------------------------------------------------------------------

Job Overview (Num Nodes = 1, Machine = Frontier)
--> Start time = 2026-05-25 12:28:51
--> End   time = 2026-05-25 12:30:36
--> Duration  = 105 secs

GPU Statistics:

        | Utilization (%) |  Memory Use (%) | Temperature (C) |    Power (W)     | Energy (kWh) |
  GPU # |   Max    Mean   |   Max    Mean   |   Max    Mean   |   Max     Mean   |    Total     |
  ---------------------------------------------------------------------------------------------------
    0   | 100.00  49.75   |  3.10   1.80    | 57.00  48.70    | 393.00  273.60   |  5.10e-03    |
    ...
```

How to interpret:
- **One row per GCD** (8 rows on a full MI250X node). Sum the `Energy (kWh)` column across GPUs (and nodes) for total job energy. On Frontier, power and energy may be reported per MI250X package rather than per GCD; see [references/omnistat-frontier.md](references/omnistat-frontier.md) before summing.
- **Energy (kWh) Total** is the headline number for efficiency comparisons — normalize by useful work (e.g. samples or tokens) to get Wh/sample.
- **Utilization Mean** near 100% = compute-bound; low mean over a long job = idle/loading time wasting energy (a key optimization target — loading and idle often dominate total job energy).

## Exploring results locally

The archived VictoriaMetrics database is at `/<OUTPUTDIR>/data_prom_<JOBID>/`. User can visualize it on their local machine with the upstream "Exploring results locally" workflow (`docker compose up` using the `docker/` directory of the Omnistat source tree) using Grafana dashboards over the collected time series.

## Known limitations

| Symptom | Cause | Fix |
| ------- | ----- | --- |
| `KeyError: 'omnistat.query'` at query time | Missing config section | Add `[omnistat.query]` with `prometheus_url` and `system_name` |
| No data; shutdown takes ~0.01 s; no `exporter.log` | Exporter did not start on the compute nodes | See [references/omnistat-frontier.md](references/omnistat-frontier.md); Frontier does not use the `--localjob` workaround |
| Only one SMI collector allowed / collector error | Both `rocm_smi` and `amd_smi` enabled | Set `enable_amd_smi = False` |

## Resources

- [Omnistat (ROCm) — GitHub](https://github.com/ROCm/omnistat) — source, config reference, and the "Exploring results locally" Grafana workflow
- [VictoriaMetrics releases](https://github.com/VictoriaMetrics/VictoriaMetrics/releases) — pick a plain `vX.Y.Z` (community) build
- Omnistat on Frontier (module, storage, MI250X energy accounting, helper scripts): [references/omnistat-frontier.md](references/omnistat-frontier.md)
