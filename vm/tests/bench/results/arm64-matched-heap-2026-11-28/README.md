# ARM64 · matched object heap · 2026-11-28

Samaltak [`11db0f9`](https://github.com/schani/samaltak/commit/11db0f950ab469599b47c45609b5dc93d4c8a5e5), Pharo 12 (VM 10.3.12) and Pharo 14 (VM 12.0.6-beta) on an Apple M2 Max (12 cores), macOS 26.7. Samaltak: Apple clang 21, no PGO. The steps and flags are those of the [AMD64 run](../amd64-matched-heap-2026-11-28/README.md); Pharo 12's image is the same file, Pharo 14's a different build. Measurements ran serially, each step started at a 1-minute load of at most 3 ([log](raw/run.log)). [Build hashes and heap probes](metadata.txt) · [Per-workload results](summary.csv) · [Raw results](raw/) · Slides: `bin/samaltak run apps/BenchSlides`.

All VMs had a **280 MiB configured object-space budget**: Samaltak `--max-heap 256 --eden 16`; Pharo `--maxOldSpaceSize=268435456 --edenSize=24133632`, which maps the same 24 MiB young space here as on AMD64. Whole-process wall time includes VM startup, image loading, source file-in, compilation, JIT and exit; one lap per process at the harness's default inner size.

## Fresh-process wall time

Median of three fresh VM processes per workload and mode; `none` has one. Ratios are numerator/denominator; lower is faster. Suite ratios are geomeans of workload ratios; parentheses show wins–losses–ties.

| Suite | N | opt / P12 | opt / P14 | baseline / P12 | baseline / P14 | opt / baseline |
| --- | --- | --- | --- | --- | --- | --- |
| AWFY | 14 | 0.235× (14–0–0) | 0.229× (14–0–0) | 0.181× (14–0–0) | 0.176× (14–0–0) | 1.302× (3–11–0) |
| Micro | 9 | 0.207× (9–0–0) | 0.197× (9–0–0) | 0.124× (9–0–0) | 0.118× (9–0–0) | 1.671× (0–9–0) |
| Real-world | 16 | 0.302× (16–0–0) | 0.263× (16–0–0) | 0.323× (16–0–0) | 0.281× (16–0–0) | 0.934× (9–7–0) |
| AWFY + Micro + Real-world | 39 | 0.253× (39–0–0) | 0.234× (39–0–0) | 0.210× (39–0–0) | 0.195× (39–0–0) | 1.203× (12–27–0) |
| Adverse | 17 | 0.327× (16–1–0) | 0.311× (16–1–0) | 0.150× (16–1–0) | 0.142× (16–1–0) | 2.182× (0–17–0) |
| All shared | 56 | 0.273× (55–1–0) | 0.255× (55–1–0) | 0.190× (55–1–0) | 0.177× (55–1–0) | 1.442× (12–44–0) |
| Sam-only | 2 | — | — | — | — | 2.335× (0–2–0) |

Sam-only vs the one unjitted run: opt 0.932× (1–1–0); baseline 0.399× (2–0–0).

Largest differences (up to two each way, at least 1.25× either direction):
- opt / pharo12: MicroDict 0.160×, Mandelbrot 0.165×, AdvBecome 2.050×.
- opt / pharo14: MicroDict 0.154×, Mandelbrot 0.161×, AdvBecome 1.988×.
- baseline / pharo12: MicroFactorial 0.086×, AdvPointDict 0.091×, AdvBecome 1.960×.
- baseline / pharo14: AdvPointDict 0.085×, MicroFactorial 0.085×, AdvBecome 1.900×.
- opt / baseline: NBody 0.360×, SpectralNorm 0.410×, Recompile 3.271×, AdvPackedKeys 2.903×.

## Extremem

35 simulated minutes, 15 warm-up; all 12 runs match the tally (sessions 12,601; purchaseHash `49614845`).

| Mode | Process wall s | Post-warm-up s | Peak RSS MiB |
| --- | ---: | ---: | ---: |
| opt | 19.74 | 11.94 | 428.8 |
| baseline | 23.92 | 14.50 | 410.0 |
| Pharo 12 | 71.35 | 43.68 | 215.2 |
| Pharo 14 | 93.02 | 56.70 | 230.7 |

Process wall ratios: opt / pharo12: 0.277×; opt / pharo14: 0.212×; baseline / pharo12: 0.335×; baseline / pharo14: 0.257×.

## Benchmarks Game

All 13 programs match MD5 across all rounds and both comparisons. Each comparison uses its own opt batch; ratios use `process_ms`.

| Comparison | Geomean (wins–losses–ties) |
| --- | --- |
| opt / pharo12 | 0.197× (13–0–0) |
| opt / pharo14 | 0.177× (13–0–0) |

Largest differences: opt / pharo12: revcomp-pharo-1 0.135×, mandelbrot-pharo-1 0.141×; opt / pharo14: revcomp-pharo-1 0.113×, mandelbrot-pharo-1 0.139×. Closest: revcomp-pharo-2 (0.47× of Pharo 14) and fasta-pharo-2 (0.31×), which lose 3.3–3.4× on AMD64: Samaltak runs fasta-pharo-2 in 0.91 s here and 9.3 s there; Pharo takes about 3 s on both.

## Compile speed (diagnostic)

10 fresh processes per corpus/mode; corpus opt uses `--jit-flags eager,-bg`. Compile µs per unit (Cog: mean of whole-ms counters):

| Run vs | Corpus | baseline | cog | opt |
| --- | --- | ---: | ---: | ---: |
| pharo12 | full | 3.66 | 3.32 | 32.50 |
| pharo12 | noblock | 3.12 | 3.37 | 36.51 |
| pharo14 | full | 3.57 | 3.48 | 32.77 |
| pharo14 | noblock | 3.14 | 3.37 | 31.79 |

AWFY first laps, summed over the 14 benchmarks (in-harness JIT counters at normal thresholds):

| Run vs | Mode | Lap total ms | Compile ms | Share |
| --- | --- | ---: | ---: | ---: |
| pharo12 | baseline | 1101.3 | 3.8 | 0.3% |
| pharo12 | cog | 1756.2 | 3.0 | 0.2% |
| pharo12 | opt | 413.4 | 113.3 | 27.4% |
| pharo14 | baseline | 1065.6 | 3.4 | 0.3% |
| pharo14 | cog | 1709.1 | 3.3 | 0.2% |
| pharo14 | opt | 402.9 | 110.1 | 27.3% |

## Legacy microbenchmarks

One full suite per process, including source compilation. Medians over seven fresh processes.

| Runtime | Process wall ms | Peak RSS MiB |
| --- | ---: | ---: |
| Samaltak interpreter | 750.2 | 107.5 |
| Samaltak baseline | 205.6 | 109.9 |
| Samaltak opt | 114.2 | 121.7 |
| Pharo 12 | 685.7 | 128.0 |
| Pharo 14 | 792.9 | 142.1 |

## Reproduce

As for [AMD64](../amd64-matched-heap-2026-11-28/README.md#reproduce), with `PHARO_VM` set to `~/.cache/pharo1x/vm/Pharo.app/Contents/MacOS/Pharo` and GNU time for Extremem (`brew install gnu-time`). Then `python3 vm/tests/bench/matched_heap_summary.py vm/tests/bench/results/<dir>` writes `summary.csv` and prints these tables.
