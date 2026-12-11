"""Plots the CSV files written by tools/run_experiments.gd and tools/train_tuned.gd.

Usage (from the project folder, with Python 3 and matplotlib installed):
    python tools/plot_results.py [results_folder]

The folder defaults to ./results. One PNG is written next to each CSV group:
    schedulability_m<m>.png   analysis (dashed) vs simulation (solid), G-EDF, G-RM, P-EDF
    learned_m<m>.png          simulation ratio of Global EDF, LLF and Tuned
    overhead_m<m>.png         share of sets that still fit, one panel per scheduler, one line per kappa
    sporadic_m<m>.png         miss ratio, one panel per scheduler, one line per sporadic extra
    tuning_curve.png          training misses after each accepted hill-climbing move
    tuning_test.png           held-out sets: total misses and miss-free sets, EDF vs LLF vs Tuned
Files that are missing are skipped.
"""

import csv
import os
import sys
from collections import defaultdict

import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt  # noqa: E402

# Fixed color per scheduler (follows the scheduler, never its rank).
SCHEDULER_COLORS = {
    "Global EDF": "#257de0",
    "Global RM": "#f47230",
    "Global LLF": "#00b894",
    "Global Tuned": "#6a4ce2",
    "Partitioned EDF": "#ee7fac",
}
# One hue, light to dark, for an ordered parameter (kappa, sporadic extra).
SEQUENTIAL = ["#9ec5f4", "#5a9eeb", "#257de0", "#1a5aa6", "#103a6e"]
TEXT = "#191919"
TEXT_DIM = "#666666"
GRID = "#e6e6e6"


def read_csv(path):
    if not os.path.exists(path):
        return None
    with open(path, newline="") as f:
        return list(csv.DictReader(f))


def style(ax, title, xlabel, ylabel, ylim=(0, 1.02)):
    ax.set_title(title, color=TEXT, fontsize=11, loc="left")
    ax.set_xlabel(xlabel, color=TEXT_DIM)
    ax.set_ylabel(ylabel, color=TEXT_DIM)
    if ylim:
        ax.set_ylim(*ylim)
    ax.grid(True, color=GRID, linewidth=0.8)
    ax.set_axisbelow(True)
    for side in ("top", "right"):
        ax.spines[side].set_visible(False)
    for side in ("left", "bottom"):
        ax.spines[side].set_color("#bbbbbb")
    ax.tick_params(colors=TEXT_DIM)


def save(fig, folder, name):
    path = os.path.join(folder, name)
    fig.savefig(path, dpi=160, bbox_inches="tight", facecolor="white")
    plt.close(fig)
    print("wrote", path)


def cores_of(rows):
    return sorted({int(r["cores"]) for r in rows})


def series(rows, **match):
    """(x, y) of rows matching every key=value, sorted by u_norm; y = 'ratio'."""
    pts = [(float(r["u_norm"]), float(r["ratio"])) for r in rows
           if all(r[k] == str(v) for k, v in match.items())]
    pts.sort()
    return [p[0] for p in pts], [p[1] for p in pts]


def plot_schedulability(folder):
    rows = read_csv(os.path.join(folder, "schedulability.csv"))
    if not rows:
        return
    for m in cores_of(rows):
        sub = [r for r in rows if int(r["cores"]) == m]
        fig, ax = plt.subplots(figsize=(7.5, 4.5))
        for name in ("Global EDF", "Global RM", "Partitioned EDF"):
            color = SCHEDULER_COLORS[name]
            x, y = series(sub, scheduler=name, source="simulation")
            if x:
                ax.plot(x, y, color=color, linewidth=2, marker="o", markersize=4, label=name + " (simulation)")
            x, y = series(sub, scheduler=name, source="analysis")
            if x:
                ax.plot(x, y, color=color, linewidth=2, linestyle="--", label=name + " (analysis)")
        style(ax, "Schedulable task sets, %d cores (n = %d tasks)" % (m, 2 * m + 1),
              "Normalized utilization U / m", "Fraction schedulable")
        ax.legend(frameon=False, fontsize=8, loc="lower left")
        ax.text(1.0, -0.2, "Simulation: zero misses on the synchronous worst-case trace (an upper estimate "
                "for global scheduling).\nAnalysis: GFB (G-EDF), Andersson-Baruah-Jonsson (G-RM), "
                "First-Fit Decreasing (P-EDF).", transform=ax.transAxes, ha="right", va="top",
                fontsize=7, color=TEXT_DIM)
        save(fig, folder, "schedulability_m%d.png" % m)

        fig, ax = plt.subplots(figsize=(7.5, 4.5))
        for name in ("Global EDF", "Global LLF", "Global Tuned"):
            x, y = series(sub, scheduler=name, source="simulation")
            if x:
                ax.plot(x, y, color=SCHEDULER_COLORS[name], linewidth=2, marker="o", markersize=4, label=name)
        style(ax, "Learned scheduler vs baselines, %d cores (simulation)" % m,
              "Normalized utilization U / m", "Fraction with zero misses")
        ax.legend(frameon=False, fontsize=9, loc="lower left")
        save(fig, folder, "learned_m%d.png" % m)


def small_multiples(folder, rows, param, param_label, value_key, ylabel, title, name, ylim):
    for m in cores_of(rows):
        sub = [r for r in rows if int(r["cores"]) == m]
        names = [s for s in SCHEDULER_COLORS if any(r["scheduler"] == s for r in sub)]
        values = sorted({int(r[param]) for r in sub})
        fig, axes = plt.subplots(1, len(names), figsize=(3.2 * len(names), 3.6), sharey=True, squeeze=False)
        for ax, sched in zip(axes[0], names):
            for i, v in enumerate(values):
                pts = sorted((float(r["u_norm"]), float(r[value_key])) for r in sub
                             if r["scheduler"] == sched and int(r[param]) == v)
                color = SEQUENTIAL[min(len(SEQUENTIAL) - 1, i * (len(SEQUENTIAL) - 1) // max(1, len(values) - 1))]
                ax.plot([p[0] for p in pts], [p[1] for p in pts], color=color, linewidth=2,
                        label=param_label(v))
            style(ax, sched, "U / m", ylabel if ax is axes[0][0] else "", ylim)
        axes[0][-1].legend(frameon=False, fontsize=8, loc="best")
        fig.suptitle(title % m, x=0.01, ha="left", color=TEXT, fontsize=12)
        fig.tight_layout()
        save(fig, folder, name % m)


def plot_overhead(folder):
    rows = read_csv(os.path.join(folder, "overhead.csv"))
    if not rows:
        return
    small_multiples(folder, rows, "kappa", lambda k: "kappa = %d" % k, "ratio",
                    "Fraction that still fits", "Context-switch cost, %d cores: zero misses and "
                    "busy + switches x kappa <= H on every core", "overhead_m%d.png", (0, 1.02))


def plot_sporadic(folder):
    rows = read_csv(os.path.join(folder, "sporadic.csv"))
    if not rows:
        return
    top = max([float(r["miss_ratio"]) for r in rows] + [0.01])
    small_multiples(folder, rows, "extra_permille",
                    lambda e: "periodic" if e == 0 else "extra up to %.2g T" % (e / 1000.0),
                    "miss_ratio", "Deadline miss ratio",
                    "Sporadic arrivals, %d cores: miss ratio as gaps grow beyond T", "sporadic_m%d.png",
                    (0, top * 1.1))


def plot_tuning(folder):
    rows = read_csv(os.path.join(folder, "tuning_log.csv"))
    if rows:
        fig, ax = plt.subplots(figsize=(7.5, 4.2))
        by_start = defaultdict(list)
        for r in rows:
            by_start[int(r["start"])].append((int(r["step"]), int(r["misses"])))
        names = {0: "start: EDF", 1: "start: LLF"}
        for i, s in enumerate(sorted(by_start)):
            pts = sorted(by_start[s])
            color = SCHEDULER_COLORS["Global EDF"] if s == 0 else (
                SCHEDULER_COLORS["Global LLF"] if s == 1 else "#9c9c9c")
            ax.plot([p[0] for p in pts], [p[1] for p in pts], color=color, linewidth=2, marker="o",
                    markersize=4, label=names.get(s, "random start %d" % (s - 1)), alpha=1.0 if s < 2 else 0.7)
        style(ax, "Hill climbing on the training sets", "Accepted move", "Total deadline misses", None)
        ax.set_ylim(bottom=0)
        ax.legend(frameon=False, fontsize=8)
        save(fig, folder, "tuning_curve.png")

    rows = read_csv(os.path.join(folder, "tuning_summary.csv"))
    if rows:
        test = [r for r in rows if r["split"] == "test"]
        labels = [r["scheduler"] for r in test]
        colors = [SCHEDULER_COLORS.get("Global " + s, "#9c9c9c") for s in labels]
        fig, axes = plt.subplots(1, 2, figsize=(8, 3.6))
        for ax, key, title in ((axes[0], "misses", "Total deadline misses (lower is better)"),
                               (axes[1], "miss_free_sets", "Sets with zero misses (higher is better)")):
            vals = [int(r[key]) for r in test]
            bars = ax.bar(labels, vals, color=colors, width=0.6)
            for b, v in zip(bars, vals):
                ax.text(b.get_x() + b.get_width() / 2, b.get_height(), str(v), ha="center", va="bottom",
                        fontsize=9, color=TEXT)
            style(ax, title, "", "", None)
            ax.set_ylim(0, max(vals + [1]) * 1.15)
        sets = test[0]["sets"] if test else "?"
        fig.suptitle("Held-out test sets (%s sets, never seen in training)" % sets, x=0.01, ha="left",
                     color=TEXT, fontsize=12)
        fig.tight_layout()
        save(fig, folder, "tuning_test.png")


def main():
    folder = sys.argv[1] if len(sys.argv) > 1 else "results"
    if not os.path.isdir(folder):
        sys.exit("no results folder: %s" % folder)
    plot_schedulability(folder)
    plot_overhead(folder)
    plot_sporadic(folder)
    plot_tuning(folder)


if __name__ == "__main__":
    main()
