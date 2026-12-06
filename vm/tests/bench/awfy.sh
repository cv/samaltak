#!/bin/sh
# Are We Fast Yet plus Samaltak workloads, one VM process per benchmark. See docs/benchmarks.md.
# Prints CSV lines benchmark,iteration,microseconds, then '#' lines: VM statistics delta per benchmark and a summary.
set -u
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
DIR=$ROOT/vm/tests/bench/awfy
# unbuffered tr: BSD's -u; GNU tr has none (stdbuf where there is one)
if tr -u x x </dev/null >/dev/null 2>&1; then TR="tr -u"; elif command -v stdbuf >/dev/null; then TR="stdbuf -o0 tr"; else TR=tr; fi

AWFY="Bounce CD DeltaBlue Havlak Json List Mandelbrot NBody Permute Queens Richards Sieve Storage Towers"
MICRO="MicroFib MicroLoop MicroFloats MicroSends MicroBlocks MicroDict MicroStrings MicroAlloc MicroFactorial"
WORKLOADS="Recompile TextRendering"
REALWORLD="BinaryTrees Fasta KNucleotide ReverseComplement SpectralNorm Pidigits Strings Dictionaries OrderedCollections Sorting Enumeration PrintParse Exceptions Megamorphic DeepRecursion Perform"
ADVERSE="AdvPointDict AdvPackedKeys AdvFloatSet AdvArrayKeys AdvAlignedInts AdvHugePrint AdvBigPrint AdvPingPong AdvDeepPingPong AdvYield AdvForkJoin AdvFork AdvBecome AdvValueWithArguments AdvBlocks AdvPerform3 AdvFractions AdvIdWindow AdvRemoveInOrder AdvDenseIds AdvWidenString AdvReshape AdvAllInstances"

usage() {
    cat <<EOF
usage: $0 [options] [benchmark[:inner] ...]
  --vm PATH         VM binary (default vm/build/samaltak; with --pharo \$PHARO_VM)
  --image PATH      image (default build/samaltak.image; with --pharo \$PHARO_IMAGE)
  --vm-args ARGS    extra VM arguments, e.g. '--jit baseline'
  --pharo           run on Pharo 14 (all but the Samaltak workloads)
  --pharo-init EXPR Smalltalk Pharo evaluates after the file-ins, before the benchmark
  --init EXPR       Smalltalk Samaltak evaluates so, e.g. 'Profiler default stop'
  --suite NAME      awfy (default), micro, workloads, realworld, adverse or all (all but realworld and adverse)
  -n N              iterations per benchmark (default 30)
  -i N              inner iterations for every benchmark (default: per benchmark, see inner())
  -o FILE           also write CSV and '#' lines to FILE
  --ms              show each lap and the summary in words and milliseconds (FILE gets the CSV)
  --cpus LIST|big   run pinned (taskset -c LIST); big: the cores of the highest maximum frequency (Linux;
                    a big.LITTLE machine runs an unpinned VM on either kind of core, e.g. half as fast on an A725)
  --cpu             measure the CPU time of the thread running Smalltalk instead of wall time (load matters less)
  --process-time    add wall_us and peak_rss_kib per VM launch, without changing lap timers
                    includes startup, file-ins, JIT, --go waits and exit (Linux/macOS, Python 3.8+)
                    prints benchmark output after VM exit
  --go FILE         a start gun: once loaded, create FILE.ready and wait for FILE before the first lap
  --summary FILE... only summarize result files (one invocation each; steady = median over files)
EOF
    exit 2
}

# Inner iterations: a steady-state iteration takes 20-200 ms on the interpreter, except where
# upstream verifies only one non-trivial size (CD 100 of 2..1000, Havlak 1, Mandelbrot 500, NBody 250000).
inner() {
    case $1 in
    Bounce) echo 400 ;; CD) echo 100 ;; DeltaBlue) echo 8000 ;; Havlak) echo 1 ;; Json) echo 7 ;;
    List) echo 300 ;; Mandelbrot) echo 500 ;; NBody) echo 250000 ;; Permute) echo 300 ;;
    Queens) echo 400 ;; Richards) echo 7 ;; Sieve) echo 700 ;; Storage) echo 300 ;; Towers) echo 100 ;;
    Recompile) echo 3 ;; TextRendering) echo 200 ;;
    *) echo 1 ;;
    esac
}

# What is shown: as it is, or with --ms each lap and the summary in words and milliseconds.
show() {
    if [ "$MS" = 1 ]; then
        awk -v cpu="$CPU_LABEL" '/^[A-Za-z0-9]+,[0-9]+,-?[0-9]+$/ { split($0, a, ","); printf "%s lap %d: %.1f ms%s\n", a[1], a[2], a[3] / 1000, cpu; fflush(); next }
            /^# (run|stats|total|benchmark) / { next }
            /^# [A-Za-z0-9]+ +[0-9]+ +[0-9.]+ +[0-9.]+ +[0-9.]+$/ {
                printf "%s: first lap %.1f ms, steady state %.1f ms a lap, total %.1f s%s\n", $2, $4, $5, $6 / 1000, cpu; fflush(); next }
            { print; fflush() }'
    else
        cat
    fi
}

file_of() {
    case $1 in
    Micro*) echo Micro ;;
    Adv*) echo Adverse ;;
    Recompile|TextRendering) echo Workloads ;;
    Fb*) echo Fallbacks ;;
    *) case " $REALWORLD " in *" $1 "*) echo RealWorld ;; *) echo "$1" ;; esac ;;
    esac
}

summarize() {
    # stdin: CSV and '#' lines, a line '#file N' before each invocation's lines
    awk -F, '
    /^#file / { f = $0; sub(/^#file /, "", f); next }
    /^[A-Za-z0-9]+,[0-9]+,-?[0-9]+$/ {
        b = $1; if (!(b in seen)) { seen[b] = 1; order[++nb] = b }
        k = b SUBSEP f; n[k]++; t[k, n[k]] = $3; tot[k] += $3; if (!(k in files)) { files[k] = 1; fl[b] = fl[b] " " f }
    }
    function median(a, m,   i, j, x) {
        for (i = 2; i <= m; i++) { x = a[i]; for (j = i - 1; j >= 1 && a[j] > x; j--) a[j + 1] = a[j]; a[j + 1] = x }
        return m % 2 ? a[(m + 1) / 2] : (a[m / 2] + a[m / 2 + 1]) / 2
    }
    END {
        printf "# %-18s %6s %10s %10s %10s\n", "benchmark", "runs", "first_ms", "steady_ms", "total_ms"
        for (i = 1; i <= nb; i++) {
            b = order[i]; nr = split(substr(fl[b], 2), fs, " ")
            for (r = 1; r <= nr; r++) {
                k = b SUBSEP fs[r]; m = n[k]; h = int(m / 2); c = 0
                delete s; for (j = h + 1; j <= m; j++) s[++c] = t[k, j]
                st[r] = median(s, c); fi[r] = t[k, 1]; to[r] = tot[k]
            }
            printf "# %-18s %6d %10.1f %10.1f %10.1f\n", b, nr, median(fi, nr) / 1000, median(st, nr) / 1000, median(to, nr) / 1000
        }
    }'
}

# The logical CPUs of the highest cpuinfo_max_freq, comma-separated (the big cores).
big_cpus() {
    grep -H . /sys/devices/system/cpu/cpu[0-9]*/cpufreq/cpuinfo_max_freq 2>/dev/null | awk -F: '
        { n = split($1, p, "/"); c = substr(p[n - 2], 4); f[c] = $2 + 0; if ($2 + 0 > m) m = $2 + 0 }
        END { for (c in f) if (f[c] == m) s = s (s == "" ? "" : ",") c; print s }'
}

run_vm() {
    if [ "$PROCESS_TIME" = 1 ]; then
        # Spool output so row parsing cannot delay VM exit.
        python3 "$ROOT/vm/tests/bench/process_time.py" --output "$TIMED/metrics" -- "$@" >"$TIMED/stdout" 2>"$TIMED/stderr"
        cat "$TIMED/stderr" >&2
        cat "$TIMED/stdout"
    else
        "$@" 2>&1
    fi
}

VM= IMAGE= VMARGS= PHARO=0 CPUS= PIN= SUITE=awfy N=30 INNER= OUT= SUMMARY=0 MS=0 CPU=0 CPU_LABEL= GO= PHARO_INIT= INIT= PROCESS_TIME=0
while [ $# -gt 0 ]; do
    case $1 in
    --vm) VM=$2; shift ;;
    --image) IMAGE=$2; shift ;;
    --vm-args) VMARGS=$2; shift ;;
    --pharo) PHARO=1 ;;
    --pharo-init) PHARO_INIT=$2; shift ;;
    --init) INIT=$2; shift ;;
    --suite) SUITE=$2; shift ;;
    -n) N=$2; shift ;;
    -i) INNER=$2; shift ;;
    -o) OUT=$2; shift ;;
    --ms) MS=1 ;;
    --cpus) CPUS=$2; shift ;;
    --cpu) CPU=1 CPU_LABEL=' of CPU' ;;
    --process-time) PROCESS_TIME=1 ;;
    --go) GO=$2; shift ;;
    --summary) SUMMARY=1 ;;
    --inner) inner "$2"; exit 0 ;;
    --file-of) file_of "$2"; exit 0 ;;
    -h|--help) usage ;;
    -*) usage ;;
    *) break ;;
    esac
    shift
done

if [ $SUMMARY = 1 ]; then
    [ $# -gt 0 ] || usage
    i=0
    for f in "$@"; do i=$((i + 1)); echo "#file $i"; cat "$f"; done | summarize
    exit 0
fi

if [ $# -eq 0 ]; then
    case $SUITE in
    awfy) set -- $AWFY ;;
    micro) set -- $MICRO ;;
    workloads) set -- $WORKLOADS ;;
    realworld) set -- $REALWORLD ;;
    adverse) set -- $ADVERSE ;;
    all) set -- $AWFY $MICRO $WORKLOADS ;;
    *) usage ;;
    esac
fi

if [ "$PROCESS_TIME" = 1 ] && ! command -v python3 >/dev/null; then
    echo "--process-time requires Python 3.8+" >&2
    exit 2
fi

if [ $PHARO = 1 ]; then
    # the VM's launcher: the app's on macOS, the zip's script on Linux
    if [ "$(uname -s)" = Darwin ]; then PHARO_LAUNCHER=$HOME/.cache/pharo14/vm/Pharo.app/Contents/MacOS/Pharo; else PHARO_LAUNCHER=$HOME/.cache/pharo14/vm/pharo; fi
    VM=${VM:-${PHARO_VM:-$PHARO_LAUNCHER}}
    IMAGE=${IMAGE:-${PHARO_IMAGE:-$HOME/.cache/pharo14/bench.image}}
    # Filing in writes to the image's .changes and pharo-local: work on a copy.
    WORK=$(mktemp -d)
    SRCIMAGE=$IMAGE src=$(dirname "$IMAGE")
    cp "$IMAGE" "$WORK/awfy.image"
    [ -f "${IMAGE%.image}.changes" ] && cp "${IMAGE%.image}.changes" "$WORK/awfy.changes"
    for s in "$src"/*.sources; do [ -f "$s" ] && cp "$s" "$WORK/"; done
    IMAGE=$WORK/awfy.image
    mkdir "$WORK/st"
    for f in "$DIR"/*.st; do awk -f "$ROOT/vm/tests/bench/pharo14.awk" "$f" > "$WORK/st/${f##*/}"; done
    DIR=$WORK/st
else
    VM=${VM:-$ROOT/vm/build/samaltak}
    IMAGE=${IMAGE:-$ROOT/build/samaltak.image}
fi

if [ -n "$CPUS" ]; then
    [ "$CPUS" = big ] && CPUS=$(big_cpus)
    [ -n "$CPUS" ] && command -v taskset >/dev/null || { echo "$0: --cpus needs taskset and Linux's cpufreq" >&2; exit 2; }
    PIN="taskset -c $CPUS"
fi

LOG=$(mktemp)
ALL=$(mktemp)
TIMED=
trap 'rm -rf "$LOG" "$ALL" ${WORK:+"$WORK"} ${TIMED:+"$TIMED"}' EXIT
if [ "$PROCESS_TIME" = 1 ]; then TIMED=$(mktemp -d) || exit 1; fi
status=0
echo "# awfy $(date '+%Y-%m-%d %H:%M') vm=$VM image=${SRCIMAGE:-$IMAGE} vm-args='$VMARGS' iterations=$N${CPUS:+ cpus=$CPUS}${PHARO_INIT:+ pharo-init='$PHARO_INIT'}${INIT:+ init='$INIT'}" | tee -a "$ALL" | show
for spec in "$@"; do
    b=${spec%%:*}
    if [ "$b" != "$spec" ]; then in=${spec#*:}; else in=${INNER:-$(inner "$b")}; fi
    if [ $PHARO = 1 ] && [ "$(file_of "$b")" = Workloads ]; then
        echo "# skipped $b (Samaltak only)" | tee -a "$ALL" | show
        continue
    fi
    echo "# run $b inner=$in" | tee -a "$ALL" | show
    if [ "$PROCESS_TIME" = 1 ]; then : > "$TIMED/metrics"; fi
    files="'Harness' 'Core' '$(file_of "$b")'"
    run="(Smalltalk at: #Harness) new run: #('$b' '$N' '$in')"
    if [ $PHARO = 1 ]; then
        [ $CPU = 1 ] && files="'PharoCPU' $files"
        [ -n "$PHARO_INIT" ] && run="$PHARO_INIT. $run"
        [ -n "$GO" ] && run="'$GO.ready' asFileReference ensureCreateFile. ['$GO' asFileReference exists] whileFalse: [(Delay forMilliseconds: 2) wait]. $run"
        expr="[#('Pharo' $files) do: [:n | ('$DIR/', n, '.st') asFileReference fileIn]. $run. ''] on: Error do: [:e | 'ERROR ', e class name, ': ', e messageText]"
        (cd "$WORK" 2>&1 && run_vm $PIN "$VM" --headless $VMARGS "$IMAGE" eval "$expr")
    else
        [ $CPU = 1 ] && files="'SamaltakCPU' $files"
        [ -n "$INIT" ] && run="$INIT. $run"
        [ -n "$GO" ] && run="(FileStream forceNewFileNamed: '$GO.ready') close. [File exists: '$GO'] whileFalse: [(Delay forMilliseconds: 2) wait]. $run"
        expr="[#('Samaltak' $files) do: [:n | Compiler fileIn: '$DIR/', n, '.st']. $run. ''] on: Error do: [:e | 'ERROR ', e class name, ': ', e messageText]"
        run_vm $PIN "$VM" $VMARGS "$IMAGE" --headless --eval "$expr"
    fi | tee "$LOG" | $TR '\r' '\n' | grep --line-buffered -E '^[A-Za-z0-9]+,[0-9]+,-?[0-9]+$|^# ' | tee -a "$ALL" | show
    if grep -q "ERROR" "$LOG" || ! grep -q "^$b,$N," "$LOG" ||
        { [ "$PROCESS_TIME" = 1 ] && { ! read -r wall_us peak_rss_kib < "$TIMED/metrics" || grep -q "ERROR" "$TIMED/stderr"; }; }; then
        echo "# FAILED $b" | tee -a "$ALL" | show
        grep -v -E '^[A-Za-z0-9]+,[0-9]+,-?[0-9]+$|^# ' "$LOG" | head -20 >&2
        status=1
    elif [ "$PROCESS_TIME" = 1 ]; then
        printf '# process %s wall_us=%s peak_rss_kib=%s\n' "$b" "$wall_us" "$peak_rss_kib" | tee -a "$ALL" | show
    fi
done
{ echo "#file 1"; cat "$ALL"; } | summarize | tee -a "$ALL" | show
[ -n "$OUT" ] && cp "$ALL" "$OUT"
exit $status
