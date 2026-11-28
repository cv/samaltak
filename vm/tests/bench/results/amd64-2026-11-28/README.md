# AMD64 · 2026-11-28

[Matched-heap, whole-process run](../amd64-matched-heap-2026-11-28/README.md).

Samaltak [`2dfb5c7`](https://github.com/schani/samaltak/commit/2dfb5c728ea3cdff8810e82b9492964e98df9519) (main when the run started), Pharo 12 (image `7d5f14c`, Cog `v10.3.13+0.b3d41c1`), and Pharo 14 (image `e158459`, Cog `v12.0.7-beta+0.8a80d72`). Linux AMD64, AMD EPYC 7B13, two sibling vCPUs, Debian 12. Samaltak: GCC 12.2, `-O2 -flto=auto`, no PGO, SDL 3.2.24. Default VM settings except the indicated JIT modes; the heaps were not matched. Runs did not overlap. See [build and binary details](metadata.txt).

## AWFY harness

Samaltak time divided by Pharo time (lower is better). Each cell is the geometric mean and the number of workloads with a lower median. [Per-workload data](awfy-summary.csv) includes first laps and interpreter timings; [raw laps](raw/) include VM counters.

| Suite | Opt / Pharo 12 | Opt / Pharo 14 | Baseline / Pharo 12 | Baseline / Pharo 14 |
| --- | ---: | ---: | ---: | ---: |
| AWFY (14) | 0.273 (14/14) | 0.264 (14/14) | 0.786 (11/14) | 0.759 (11/14) |
| Micro (9) | 0.215 (9/9) | 0.227 (9/9) | 0.446 (8/9) | 0.471 (7/9) |
| Real-world (16) | 0.298 (15/16) | 0.317 (15/16) | 0.447 (14/16) | 0.476 (14/16) |
| Combined (39) | 0.268 (38/39) | 0.275 (38/39) | 0.547 (33/39) | 0.561 (32/39) |
| Adverse (17) | 0.643 (11/17) | 0.749 (11/17) | 1.139 (10/17) | 1.326 (8/17) |

`opt` loses only Megamorphic in the combined suite (1.12× and 1.13×). On Adverse, `AdvBecome` takes 1.85 s in `opt` versus 0.84 ms and 0.73 ms in Pharo. The 39-workload first-lap geometric means are 0.294 and 0.314 for `opt`, and 0.514 and 0.548 for `baseline`.

`awfy.sh --cpu` starts each lap after image loading and source compilation. It includes GC and JIT compilation on the main thread during the lap, not Samaltak's background optimizer worker. Fresh process per benchmark; 3 interleaved invocations of 30 laps for AWFY, Micro and the two Samaltak-only workloads, and 10 for Real-world and Adverse. Steady time is the median of the last half of each invocation, then the median across invocations. Interpreter: one invocation of 10 laps per workload.

| Samaltak-only workload | Interpreter (ms) | Baseline (ms) | Opt (ms) |
| --- | ---: | ---: | ---: |
| Recompile | 352.0 | 81.9 | 48.3 |
| TextRendering (display list, no GPU) | 256.5 | 114.5 | 90.8 |

Scope: comparisons with Pharo; no C, JVM, GNU Smalltalk or Samaltak-only FFI experiments.

## Supplemental benchmarks

### Benchmarks Game

Samaltak opt / Pharo wall time (in-image / whole process), ratios of three-run medians. Lower is faster. In-image includes JIT and GC; whole process adds startup, file-in and exit. All 13 programs matched output hashes in every pair at the harness's default sizes.

| Program | Pharo 12 | Pharo 14 |
| --- | --- | --- |
| binarytrees-pharo-1 | 0.455× / 0.424× | 0.457× / 0.418× |
| fannkuchredux-pharo-1 | 0.29× / 0.277× | 0.286× / 0.272× |
| fasta-pharo-1 | 0.967× / 0.942× | 1.02× / 0.989× |
| fasta-pharo-2 | 4.07× / 3.61× | 4.36× / 3.8× |
| knucleotide-pharo-1 | 0.242× / 0.242× | 0.246× / 0.245× |
| knucleotide-pharo-2 | 0.263× / 0.262× | 0.225× / 0.225× |
| mandelbrot-pharo-1 | 0.193× / 0.193× | 0.191× / 0.191× |
| mandelbrot-pharo-2 | 0.203× / 0.204× | 0.213× / 0.213× |
| nbody-pharo-1 | 0.241× / 0.242× | 0.241× / 0.241× |
| pidigits-pharo-1 | 0.18× / 0.18× | 0.18× / 0.18× |
| revcomp-pharo-1 | 0.808× / 0.797× | 0.931× / 0.907× |
| revcomp-pharo-2 | 4.21× / 3.73× | 4.34× / 3.81× |
| spectralnorm-pharo-1 | 0.222× / 0.22× | 0.216× / 0.214× |
| **Geomean (13 programs)** | 0.461× / 0.447× | 0.466× / 0.45× |

### Extremem

Tallies match across 12/12 validated runs (sessions=12601, purchaseHash=49614845). Medians of three invocations per row. Measured wall time, event p99 and GC pauses cover minutes 16–35; process wall, CPU (user + sys) and peak RSS include setup and warmup. Virtual time, single simulation thread; GC pauses are VM-reported time per event.

| Runtime | Measured wall s | Process wall s | CPU s | Peak RSS MiB | Prep p99 ms | Decision p99 ms | GC pauses | GC pause sum ms |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Samaltak baseline | 17.55 | 29.65 | 29.86 | 439.1 | 2.20 | 4.06 | 737 | 378.2 |
| Samaltak opt | 12.44 | 21.21 | 21.37 | 455.9 | 1.51 | 3.06 | 701 | 397.2 |
| Pharo 12 | 66.68 | 109.10 | 109.62 | 190.3 | 6.43 | 19.84 | 685 | 3784.0 |
| Pharo 14 | 73.41 | 120.55 | 121.18 | 201.7 | 6.60 | 22.66 | 685 | 3560.0 |

### Compile speed

Non-block corpus: counter µs per compiled method, on 30 fresh processes per corpus/config. Divide median compile time (Cog: mean of whole-millisecond counters) by median compiled units. With the background worker enabled, eager opt reported only 373–374 compiled units for 591 probes; it did not finish the same compile workload as baseline or Cog.

| Comparison | Non-block probes | Baseline µs/method | Opt µs/method | Cog µs/method | Baseline AWFY share | Opt AWFY share | Cog AWFY share |
| --- | --- | --- | --- | --- | --- | --- | --- |
| Pharo 12 | 591 | 5.54 | 54.74 | 4.16 | 0.4% | 25.0% | 0.3% |
| Pharo 14 | 591 | 5.58 | 55.00 | 4.49 | 0.4% | 25.4% | 0.3% |

AWFY share sums mean compile times over 14 benchmarks and divides by the sum of median first-lap times (five runs per config). AWFY completion is checked from reported counts and totals; individual laps and compile samples are not retained. Zero can reflect timer granularity.

### Legacy microbenchmarks

Best of seven fresh invocations, in-image wall ms. Each minimum is selected independently; these are not median or steady-state measurements. Timings are quantized to ms; the suite prints no checksums.

| Benchmark | Samaltak interp. | Samaltak baseline | Samaltak opt | Pharo 12 | Pharo 14 |
| --- | --- | --- | --- | --- | --- |
| fib: 30 | 49 | 8 | 6 | 11 | 11 |
| loop 30M | 173 | 38 | 23 | 86 | 84 |
| floats 3M | 43 | 19 | 4 | 60 | 61 |
| sends 10M | 220 | 32 | 8 | 38 | 35 |
| blocks 10M | 230 | 48 | 13 | 47 | 43 |
| dict 300k | 383 | 243 | 90 | 909 | 991 |
| strings 300k | 286 | 115 | 161 | 136 | 114 |
| alloc 3M | 328 | 141 | 62 | 208 | 190 |
| 1000! x30 | 2 | 2 | 9 | 31 | 22 |

## Reproduce

Build the measured Samaltak revision with `make -j2 CC=cc NO_PGO=1 image`. Set `PHARO_VM` to the Linux launcher (`pharo-vm/pharo`) and `PHARO_IMAGE` to its image, both absolute paths. From `vm/tests/bench`:

```sh
./awfy.sh --cpu --suite realworld -n 10 --vm-args '--jit opt'
./awfy.sh --cpu --suite realworld -n 10 --pharo
VMARGS='--jit opt' ./benchmarksgame.sh -n 3
./extremem.sh --pharo simulationMinutes=35 warmupMinutes=15
./compile-speed.sh all -n 30 -a 5
```

Repeat for the other suites, modes and Pharo version. Use `extremem.sh --vm-args '--jit opt'` (or `baseline`) for Samaltak. For compile speed on Linux, expose the three `/proc/loadavg` values as `{ 1min 5min 15min }` through a local `sysctl -n vm.loadavg` shim; the harness uses the BSD format. The legacy table uses `suite-samaltak.st` and `suite-pharo.st`.
