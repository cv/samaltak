#!/usr/bin/env python3
"""Summarize a matched-heap results directory (results/<name>/raw): writes summary.csv beside raw/ and prints the
README's tables as Markdown. Raw layout: <mode>-<suite>-<round>.csv (awfy.sh --process-time), extremem-<mode>-<round>.txt,
benchmarksgame-<pharo>.txt, compile-speed-<pharo>.csv, legacy-process.csv."""
import csv, glob, math, os, re, statistics, sys

MODES = ["opt", "baseline", "pharo12", "pharo14", "none"]
SUITES = ["awfy", "micro", "realworld", "adverse", "workloads"]
SUITE_NAMES = {"awfy": "AWFY", "micro": "Micro", "realworld": "Real-world", "adverse": "Adverse", "workloads": "Sam-only"}
PAIRS = [("opt", "pharo12"), ("opt", "pharo14"), ("baseline", "pharo12"), ("baseline", "pharo14"), ("opt", "baseline")]


def geomean(xs):
    return math.exp(sum(math.log(x) for x in xs) / len(xs))


def record(rs):
    return "(%d–%d–%d)" % (sum(r < 1 for r in rs), sum(r > 1 for r in rs), sum(r == 1 for r in rs))


def awfy_runs(raw):
    """{(suite, workload): {mode: [(wall_ms, lap_ms, rss_kib), ...]}}"""
    runs = {}
    for path in sorted(glob.glob(os.path.join(raw, "*-*-[0-9]*.csv"))):
        m = re.match(r"(\w+)-(\w+)-\d+\.csv$", os.path.basename(path))
        if not m or m.group(1) not in MODES or m.group(2) not in SUITES:
            continue
        mode, suite = m.groups()
        laps = {}
        for line in open(path):
            p = re.match(r"([A-Za-z0-9]+),1,(-?\d+)$", line.strip())
            if p:
                laps[p.group(1)] = int(p.group(2)) / 1000
            p = re.match(r"# process (\S+) wall_us=(\d+) peak_rss_kib=(\d+)", line)
            if p:
                runs.setdefault((suite, p.group(1)), {}).setdefault(mode, []).append(
                    (int(p.group(2)) / 1000, laps.get(p.group(1)), int(p.group(3))))
    return runs


def extremem_runs(raw):
    runs = {}
    for path in sorted(glob.glob(os.path.join(raw, "extremem-*-*.txt"))):
        mode = os.path.basename(path).split("-")[1]
        mins, warm, wall, rss = [], 15, None, None
        for line in open(path):
            if line.startswith("Extremem,"):
                mins.append(int(line.split(",")[2]))
            m = re.search(r"warmupMinutes=(\d+)", line)
            if m and line.startswith("# extremem"):
                warm = int(m.group(1))
            m = re.match(r"# process wall_s=([\d.]+) .* maxrss_kb=(\d+)", line)
            if m:
                wall, rss = float(m.group(1)) * 1000, int(m.group(2))
        tally = re.search(r"sessions=(\d+).*purchaseHash=(\d+)", open(path).read())
        runs.setdefault(mode, []).append((wall, sum(mins[warm:]) / 1000, rss, tally.groups() if tally else None))
    return runs


def bg_runs(raw):
    """{pharo: {program: {system: [(run_ms, proc_ms, md5)]}}}"""
    out = {}
    for path in sorted(glob.glob(os.path.join(raw, "benchmarksgame-*.txt"))):
        pharo = os.path.basename(path)[len("benchmarksgame-"):-4]
        for line in open(path):
            f = line.strip().split(",")
            if len(f) == 6 and not line.startswith("#"):
                out.setdefault(pharo, {}).setdefault(f[0], {}).setdefault(f[1], []).append((int(f[3]), int(f[4]), f[5]))
    return out


def med(rows, i):
    vals = [r[i] for r in rows if r[i] is not None]
    return statistics.median(vals) if vals else None


def main():
    res = sys.argv[1]
    raw = os.path.join(res, "raw")
    runs = awfy_runs(raw)
    xm = extremem_runs(raw)
    bg = bg_runs(raw)
    cols = ["suite", "workload", "body_metric", "md5"]
    groups = MODES + ["opt_pharo12", "opt_pharo14"]
    for g in groups:
        cols += [g + "_n", g + "_wall_ms", g + "_body_ms", g + "_peak_rss_kib"]
    ratio_cols = ["opt_over_pharo12", "opt_over_pharo14", "baseline_over_pharo12", "baseline_over_pharo14",
                  "opt_over_baseline", "opt_over_none", "baseline_over_none", "opt_pharo12_over_pharo12", "opt_pharo14_over_pharo14"]
    rows = []

    def row(suite, workload, metric, md5, data):
        r = {"suite": suite, "workload": workload, "body_metric": metric, "md5": md5 or ""}
        for g, rs in data.items():
            r[g + "_n"] = len(rs)
            for i, k in enumerate(["_wall_ms", "_body_ms", "_peak_rss_kib"]):
                v = med(rs, i)
                r[g + k] = "" if v is None else round(v, 3)
        for c in ratio_cols:
            a, b = c.split("_over_")
            if r.get(a + "_wall_ms") not in (None, "") and r.get(b + "_wall_ms") not in (None, ""):
                r[c] = r[a + "_wall_ms"] / r[b + "_wall_ms"]
        rows.append(r)
        return r

    for suite in SUITES:
        for (s, w), data in runs.items():
            if s == suite:
                row(suite, w, "lap", None, data)
    if xm:
        row("extremem", "Extremem", "post_warmup_simulation", None, {m: [r[:3] for r in v] for m, v in xm.items()})
    programs = sorted({p for d in bg.values() for p in d})
    for p in programs:
        data, md5s = {}, set()
        for pharo, d in bg.items():
            for system, rs in d.get(p, {}).items():
                g = pharo if system == "pharo" else "opt_" + pharo
                data[g] = [(r[1], r[0], None) for r in rs]
                md5s |= {r[2] for r in rs}
        row("benchmarksgame", p, "run", "/".join(sorted(md5s)), data)
    with open(os.path.join(res, "summary.csv"), "w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=cols + ratio_cols, extrasaction="ignore")
        w.writeheader()
        for r in rows:
            w.writerow({k: ("%.9g" % v if isinstance(v, float) else v) for k, v in r.items()})

    # Fresh-process wall time
    print("| Suite | N | " + " | ".join("%s / %s" % (a, b.replace("pharo", "P")) for a, b in PAIRS) + " |")
    print("| --- | --- |" + " --- |" * len(PAIRS))
    shared = [r for r in rows if r["suite"] in ("awfy", "micro", "realworld", "adverse")]
    lines = [(SUITE_NAMES[s], [r for r in shared if r["suite"] == s]) for s in ("awfy", "micro", "realworld")]
    lines += [("AWFY + Micro + Real-world", [r for r in shared if r["suite"] != "adverse"]),
              ("Adverse", [r for r in shared if r["suite"] == "adverse"]), ("All shared", shared),
              ("Sam-only", [r for r in rows if r["suite"] == "workloads"])]
    for name, rs in lines:
        cells = []
        for a, b in PAIRS:
            rat = [r[a + "_over_" + b] for r in rs if a + "_over_" + b in r]
            cells.append("%.3f× %s" % (geomean(rat), record(rat)) if rat else "—")
        print("| %s | %d | %s |" % (name, len(rs), " | ".join(cells)))
    sam = [r for r in rows if r["suite"] == "workloads"]
    if sam and all("opt_over_none" in r for r in sam):
        print("\nSam-only vs the one unjitted run: " + "; ".join(
            "%s %.3f× %s" % (m, geomean([r[m + "_over_none"] for r in sam]), record([r[m + "_over_none"] for r in sam]))
            for m in ("opt", "baseline")) + ".")
    print("\nLargest differences (up to two each way, at least 1.25× either direction):")
    for a, b in PAIRS:
        rat = sorted((r[a + "_over_" + b], r["workload"]) for r in shared if a + "_over_" + b in r)
        if b == "baseline":
            rat = sorted((r[a + "_over_" + b], r["workload"]) for r in shared + sam if a + "_over_" + b in r)
        lo = [x for x in rat[:2] if x[0] <= 1 / 1.25]
        hi = [x for x in rat[::-1][:2] if x[0] >= 1.25]
        print("- %s / %s: %s." % (a, b, ", ".join("%s %.3f×" % (w, v) for v, w in lo + hi) or "none"))

    # Extremem
    if xm:
        print("\n| Mode | Process wall s | Post-warm-up s | Peak RSS MiB |\n| --- | ---: | ---: | ---: |")
        label = {"opt": "opt", "baseline": "baseline", "pharo12": "Pharo 12", "pharo14": "Pharo 14"}
        for m in ("opt", "baseline", "pharo12", "pharo14"):
            if m in xm:
                print("| %s | %.2f | %.2f | %.1f |" % (label[m], med(xm[m], 0) / 1000, med(xm[m], 1) / 1000, med(xm[m], 2) / 1024))
        tallies = {r[3] for v in xm.values() for r in v}
        print("\nTallies: %s across %d runs." % (", ".join("sessions %s, purchaseHash %s" % t for t in tallies if t),
                                                  sum(len(v) for v in xm.values())))
        print("Process wall ratios: " + "; ".join("%s / %s: %.3f×" % (a, b, med(xm[a], 0) / med(xm[b], 0))
                                                   for a, b in PAIRS[:4] if a in xm and b in xm) + ".")

    # Benchmarks Game
    if bg:
        bgrows = [r for r in rows if r["suite"] == "benchmarksgame"]
        same = all("/" not in r["md5"] for r in bgrows)
        print("\nOutputs %s. | Comparison | Geomean (wins–losses–ties) |\n| --- | --- |" % ("all match" if same else "DIFFER"))
        for p in sorted(bg):
            rat = [r["opt_%s_over_%s" % (p, p)] for r in bgrows if "opt_%s_over_%s" % (p, p) in r]
            print("| opt / %s | %.3f× %s |" % (p, geomean(rat), record(rat)))
        for p in sorted(bg):
            rat = sorted((r["opt_%s_over_%s" % (p, p)], r["workload"]) for r in bgrows if "opt_%s_over_%s" % (p, p) in r)
            lo = [x for x in rat[:2] if x[0] <= 1 / 1.25]
            hi = [x for x in rat[::-1][:2] if x[0] >= 1.25]
            print("- opt / %s: %s." % (p, ", ".join("%s %.3f×" % (w, v) for v, w in lo + hi)))

    # Compile speed: the harness's own tables
    for path in sorted(glob.glob(os.path.join(raw, "compile-speed-*.csv"))):
        print("\n%s:" % os.path.basename(path))
        for line in open(path):
            if re.match(r"# (full|noblock) ", line) or "TOTAL" in line:
                print("    " + line[2:].rstrip())

    # Legacy
    leg = os.path.join(raw, "legacy-process.csv")
    if os.path.exists(leg):
        by = {}
        for r in csv.DictReader(open(leg)):
            by.setdefault(r["runtime"], []).append((int(r["wall_us"]) / 1000, int(r["peak_rss_kib"]) / 1024))
        print("\n| Runtime | Process wall ms | Peak RSS MiB |\n| --- | ---: | ---: |")
        for k, name in (("none", "Samaltak interpreter"), ("baseline", "Samaltak baseline"), ("opt", "Samaltak opt"),
                        ("pharo12", "Pharo 12"), ("pharo14", "Pharo 14")):
            if k in by:
                print("| %s | %.1f | %.1f |" % (name, med(by[k], 0), med(by[k], 1)))


if __name__ == "__main__":
    main()
