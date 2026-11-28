# AMD64 · matched object heap · 2026-11-28

Samaltak [`7118405`](https://github.com/schani/samaltak/commit/7118405f8ab9d053e24589287267a0d6d0682258), Pharo 12 and Pharo 14 on AMD EPYC 7B13, Debian 12. Same Pharo binaries and images as the [default-heap run](../amd64-2026-11-28/README.md). Samaltak: GCC 12.2, `-O2 -flto=auto`, no PGO. Measurements ran serially. [Build hashes and heap probes](metadata.txt) · [Per-workload results](summary.csv) · [Raw results](raw/).

All VMs had a **280 MiB configured object-space budget**: 256 MiB old space plus 24 MiB mapped young space, including both survivor spaces. Samaltak: `--max-heap 256 --eden 16`; Pharo: `--maxOldSpaceSize=268435456 --edenSize=24133632`. Pharo's flag is an input to the young-space mapping, not its measured eden size. The collectors still divide and use the space differently. The budget excludes GC copy space, JIT code and native allocations; peak RSS is reported separately where measured.

Whole-process wall time includes VM startup, image loading, source file-in and compilation, runtime JIT and exit. It excludes staging files and comparing results. For AWFY, Micro, Real-world, Adverse and the Samaltak-only workloads, each process completes one lap at the harness's default inner size. Lap timings are retained separately; they do not include startup or file-in. These are cold runs, not the earlier steady-state comparison.

## Fresh-process wall time

Median of three fresh VM processes per workload and mode, one lap per process; `none` has one process. Ratios are numerator/denominator; lower is faster. Suite ratios are geomeans of workload ratios; parentheses show wins–losses–ties.

| Suite | N | opt / P12 | opt / P14 | baseline / P12 | baseline / P14 | opt / baseline |
| --- | --- | --- | --- | --- | --- | --- |
| AWFY | 14 | 0.368× (14–0–0) | 0.359× (14–0–0) | 0.287× (14–0–0) | 0.279× (14–0–0) | 1.286× (3–11–0) |
| Micro | 9 | 0.323× (9–0–0) | 0.314× (9–0–0) | 0.195× (9–0–0) | 0.190× (9–0–0) | 1.659× (0–9–0) |
| Real-world | 16 | 0.378× (16–0–0) | 0.368× (16–0–0) | 0.425× (16–0–0) | 0.414× (16–0–0) | 0.888× (11–5–0) |
| AWFY + Micro + Real-world | 39 | 0.361× (39–0–0) | 0.352× (39–0–0) | 0.308× (39–0–0) | 0.300× (39–0–0) | 1.171× (14–25–0) |
| Adverse | 17 | 0.487× (16–1–0) | 0.473× (16–1–0) | 0.218× (16–1–0) | 0.212× (16–1–0) | 2.235× (0–17–0) |
| All shared | 56 | 0.395× (55–1–0) | 0.385× (55–1–0) | 0.277× (55–1–0) | 0.270× (55–1–0) | 1.425× (14–42–0) |
| Sam-only | 2 | — | — | — | — | 2.201× (0–2–0) |

Sam-only vs the one unjitted run: opt 0.872× (2–0–0); baseline 0.396× (2–0–0).

Largest differences (up to two each way, at least 1.25× either direction; `*` = run ranges overlap):
- opt / pharo12: Pidigits 0.223×, Mandelbrot 0.251×, AdvBecome 2.661×.
- opt / pharo14: Pidigits 0.227×, Dictionaries 0.237×, AdvBecome 2.625×.
- baseline / pharo12: AdvPackedKeys 0.138×, MicroFactorial 0.140×, AdvBecome 2.290×.
- baseline / pharo14: MicroFactorial 0.133×, AdvPackedKeys 0.134×, AdvBecome 2.259×.
- opt / baseline: NBody 0.403×, SpectralNorm 0.452×, AdvPackedKeys 3.067×, Recompile 3.065×.

## Extremem

35 simulated minutes, 15 warm-up; all 12 runs match the tally (sessions 12,601; purchaseHash `49614845`).

| Mode | Process wall s | Post-warm-up s | Peak RSS MiB |
| --- | ---: | ---: | ---: |
| opt | 19.56 | 11.57 | 448.3 |
| baseline | 28.76 | 17.14 | 433.6 |
| Pharo 12 | 97.34 | 59.52 | 193.5 |
| Pharo 14 | 111.97 | 68.74 | 205.0 |

Process wall ratios: opt / pharo12: 0.201×; opt / pharo14: 0.175×; baseline / pharo12: 0.295×; baseline / pharo14: 0.257×.

## Benchmarks Game

All 13 programs match MD5 across all rounds and both comparisons. Each comparison uses its own opt batch; ratios use `process_ms`.

| Comparison | Geomean (wins–losses–ties) |
| --- | --- |
| opt / pharo12 | 0.431× (11–2–0) |
| opt / pharo14 | 0.435× (11–2–0) |

Largest differences (≥1.25× either direction; `*` = run ranges overlap):
- opt / pharo12: mandelbrot-pharo-1 0.168×, mandelbrot-pharo-2 0.182×, revcomp-pharo-2 3.283×, fasta-pharo-2 3.167×.
- opt / pharo14: mandelbrot-pharo-2 0.169×, mandelbrot-pharo-1 0.170×, revcomp-pharo-2 3.403×, fasta-pharo-2 3.276×.

## Compile speed (diagnostic)

10 fresh processes per corpus/mode. Corpus opt uses `--jit-flags eager,-bg`; the three separate AWFY one-lap rounds use normal flags. Units/probes is a count ratio, not exact probe coverage (extra units can count). Compile counters use medians, except Cog's whole-ms counters use means.

| Run vs | Corpus | Mode | Units / probes | Compile ms | µs / unit | Failures |
| --- | --- | --- | --- | --- | --- | --- |
| pharo12 | full | baseline | 634/630 (100.6%) | 3.471 | 5.47 | 0 |
| pharo12 | full | cog | 632/630 (100.3%) | 3.000 | 4.75 | — |
| pharo12 | full | opt | 599/630 (95.1%) | 37.377 | 62.40 | 35 |
| pharo12 | noblock | baseline | 595/591 (100.7%) | 3.365 | 5.65 | 0 |
| pharo12 | noblock | cog | 592.5/591 (100.3%) | 2.100 | 3.54 | — |
| pharo12 | noblock | opt | 594.5/591 (100.6%) | 34.934 | 58.76 | 1 |
| pharo14 | full | baseline | 634/630 (100.6%) | 3.414 | 5.39 | 0 |
| pharo14 | full | cog | 633/630 (100.5%) | 2.900 | 4.58 | — |
| pharo14 | full | opt | 599/630 (95.1%) | 37.492 | 62.59 | 35 |
| pharo14 | noblock | baseline | 596/591 (100.8%) | 3.937 | 6.60 | 0 |
| pharo14 | noblock | cog | 594/591 (100.5%) | 2.800 | 4.71 | — |
| pharo14 | noblock | opt | 594.5/591 (100.6%) | 34.660 | 58.30 | 1 |

One lap: share = summed mean compile time / summed median lap time. These are in-harness JIT counters at normal thresholds, not whole-process time.

| Run vs | Mode | Lap total ms | Compile ms | Share | Largest lap share |
| --- | --- | --- | --- | --- | --- |
| pharo12 | baseline | 1711.3 | 6.2 | 0.4% | Richards (1.8%) |
| pharo12 | cog | 1940.8 | 5.0 | 0.3% | Sieve (1.1%) |
| pharo12 | opt | 679.3 | 169.8 | 25.0% | DeltaBlue (69.4%) |
| pharo14 | baseline | 1709.2 | 6.3 | 0.4% | Richards (1.6%) |
| pharo14 | cog | 1905.6 | 4.7 | 0.2% | DeltaBlue (0.9%) |
| pharo14 | opt | 672.0 | 168.8 | 25.1% | DeltaBlue (69.1%) |

## Legacy microbenchmarks

One full suite per process, including source compilation. Medians over seven fresh processes.

| Runtime | Process wall ms | Peak RSS MiB |
| --- | ---: | ---: |
| Samaltak interpreter | 1297.1 | 123.3 |
| Samaltak baseline | 316.6 | 128.6 |
| Samaltak opt | 170.4 | 137.4 |
| Pharo 12 | 817.3 | 109.6 |
| Pharo 14 | 828.9 | 117.4 |

## Reproduce

Run from the repository root. Export `PHARO_VM` and `PHARO_IMAGE` as absolute paths for each Pharo version.

```sh
make -j2 CC=cc NO_PGO=1 image
b=vm/tests/bench
sam='--max-heap 256 --eden 16'
pharo='--maxOldSpaceSize=268435456 --edenSize=24133632'
"$b/awfy.sh" --process-time -n 1 --suite realworld --vm-args "$sam --jit opt"
"$b/awfy.sh" --process-time -n 1 --suite realworld --pharo --vm-args "$pharo"
VMARGS="$sam --jit opt" PHARO_VMARGS="$pharo" "$b/benchmarksgame.sh" -n 3
"$b/extremem.sh" --pharo --vm-args "$pharo" simulationMinutes=35 warmupMinutes=15
VMARGS="$sam" PHARO_VMARGS="$pharo" OPTFLAGS=eager,-bg "$b/compile-speed.sh" all -n 10 -a 3
```

Repeat for the other suites, tiers and Pharo version. On Samaltak, run Extremem with `--vm-args "$sam --jit opt"` or `baseline`. Verify Pharo VM parameter 67 (old cap) and parameter 3 minus parameter 1 (mapped young space); the mapping depends on the host and VM. The legacy comparison times one full `suite-samaltak.st` or `suite-pharo.st` evaluation per fresh process.
