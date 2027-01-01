#!/usr/bin/env python3
"""Measures how sound, SpO2 and heart rate move together over a night copied by pull-nights.py. Needs numpy and scipy.

    scripts/analyze-night.py FOLDER

Not a medical device: this counts drops in the readings, and doesn't say what caused them.
"""
import datetime, json, pathlib, sys
import numpy as np
from scipy.signal import find_peaks

STEP = 1.0  # seconds
folder = pathlib.Path(sys.argv[1])
read_lines = lambda name: [json.loads(line) for line in (folder / name).read_text().splitlines() if line.strip()]

sound = []
for chunk in read_lines("chunks.jsonl"):
    result = folder / (pathlib.Path(chunk["file"]).stem + ".windows.json")
    if result.exists():
        sound += [(chunk["start"], w["offset"], w["level"], w["snoring"]) for w in json.loads(result.read_text())["windows"]]
sound = np.array(sorted((start / 1000 + offset + 1.5, level, snoring) for start, offset, level, snoring in sound))
health = json.loads((folder / "health.json").read_text()) if (folder / "health.json").exists() else {}
ring = health.get("ring") or {}
series = {name: np.array([(r["date"] / 1000, r["value"]) for r in ring.get(name, [])]).reshape(-1, 2) for name in ("spo2", "heartRate")}
clock = lambda t: datetime.datetime.fromtimestamp(t).strftime("%H:%M:%S")


def resample(points, grid, gap):
    """On an even grid, with NaN where the nearest readings are further apart than `gap`."""
    values = np.interp(grid, points[:, 0], points[:, 1], left=np.nan, right=np.nan)
    after = np.clip(np.searchsorted(points[:, 0], grid), 1, len(points) - 1)
    values[points[after, 0] - points[after - 1, 0] > gap] = np.nan
    return values


def correlate(x, y, lag):
    n = len(x)
    a, b = (x[:n - lag], y[lag:]) if lag >= 0 else (x[-lag:], y[:n + lag])
    ok = ~np.isnan(a) & ~np.isnan(b)
    return np.corrcoef(a[ok], b[ok])[0, 1] if ok.sum() > 60 and a[ok].std() > 0 and b[ok].std() > 0 else np.nan


def cycle(x):
    """The strongest repeat between 12 and 90 seconds: (seconds, strength)."""
    lags = np.arange(8, 95)
    r = np.array([correlate(x, x, int(l)) for l in lags])
    peaks, _ = find_peaks(np.nan_to_num(r, nan=-1))
    peaks = [p for p in peaks if 12 <= lags[p] <= 90]
    return max(((int(lags[p]), float(r[p])) for p in peaks), key=lambda c: c[1], default=(None, 0.0))


def drops(points, depth):
    """Falls of at least `depth` points from a peak within the 2 minutes before, each ending in a rise of at least `depth - 1`."""
    found, high, low, last = [], None, None, 0
    for t, v in points:
        if high is None or t - last > 30:
            high, low = (t, v), None
        last = t
        if low is None:
            if v >= high[1] or t - high[0] > 120:
                high = (t, v)
            elif high[1] - v >= depth:
                low = (t, v)
        elif v <= low[1]:
            low = (t, v)
        elif v >= low[1] + max(1, depth - 1):
            found.append((high, low))
            high, low = (t, v), None
    return found


start, end = sound[0, 0], sound[-1, 0]
print(f"Sound {clock(start)} to {clock(end)}")
spo2, rate = series["spo2"], series["heartRate"]
if len(spo2):
    values = spo2[:, 1]
    spacing = np.median(np.diff(spo2[:, 0]))
    hours = np.minimum(np.diff(spo2[:, 0]), 30).sum() / 3600
    print(f"SpO2 {clock(spo2[0, 0])} to {clock(spo2[-1, 0])}: {len(values)} readings, every {spacing:.0f} s, {hours:.2f} h, {ring.get('skipped', 0)} empty")
    print(f"  mean {values.mean():.1f}, median {np.median(values):.0f}, lowest {values.min():.0f}, 5th percentile {np.percentile(values, 5):.0f}")
    print("  time below: " + ", ".join(f"{limit}% {100 * (values < limit).mean():.1f}% of night ({(values < limit).mean() * hours * 60:.0f} min)" for limit in (94, 90, 88, 85, 80)))
    for depth in (3, 4):
        found = drops(spo2, depth)
        print(f"  drops of {depth}+ points: {len(found)}, {len(found) / hours:.1f} an hour; median depth {np.median([h[1] - l[1] for h, l in found] or [0]):.0f}")
if len(rate):
    print(f"Heart rate mean {rate[:, 1].mean():.0f}, lowest {rate[:, 1].min():.0f}, highest {rate[:, 1].max():.0f}")

print("\nHalf hours: snoring share, sound cycle (s, strength), SpO2 mean/lowest, drops of 4+ an hour, SpO2 cycle, heart rate to SpO2 and loudness to SpO2 (strongest r, lag s)")
lags = range(-45, 46)
four = drops(spo2, 4) if len(spo2) else []
offsets = []
for t in np.arange(start, end, 1800):
    grid = np.arange(t, min(t + 1800, end), STEP)
    if len(grid) < 600:
        continue
    part = sound[(sound[:, 0] >= t) & (sound[:, 0] < t + 1800)]
    if len(part) < 100:
        print(f"{clock(t)}  little sound recorded")
        continue
    level = resample(sound[:, :2], grid, 5)
    period, strength = cycle(level)
    line = f"{clock(t)}  {100 * (part[:, 2] >= health.get('startThreshold', 0.5)).mean():4.0f}%  {period}s {strength:.2f}"
    inside = spo2[(spo2[:, 0] >= t) & (spo2[:, 0] < t + 1800)] if len(spo2) else spo2
    if len(inside) > 50:
        oxygen, beats = resample(spo2, grid, 30), resample(rate, grid, 30)
        period, strength = cycle(oxygen)
        count = sum(t <= low[0] < t + 1800 for _, low in four)
        covered = np.minimum(np.diff(inside[:, 0]), 30).sum() / 3600
        line += f"  {inside[:, 1].mean():.1f}/{inside[:, 1].min():.0f}  {count / covered:5.1f}/h  {period}s {strength:.2f}"
        for name, other in (("hr", beats), ("loud", level)):
            r = np.array([correlate(other, oxygen, lag) for lag in lags])
            if not np.isnan(r).all():
                best = int(np.nanargmin(r))
                line += f"  {name} {r[best]:+.2f} at {lags[best]:+d}"
                if name == "loud":
                    offsets.append((lags[best], r[best]))
    print(line)

watch = health.get("watch") or {}
if watch.get("sleep") and len(spo2):
    print("\nBy sleep stage (Apple Watch): hours, mean SpO2, drops of 4+ an hour")
    for stage in ("awake", "rem", "core", "deep", "unspecified"):
        spans = [(s["start"] / 1000, s["end"] / 1000) for s in watch["sleep"] if s["stage"] == stage]
        hit = lambda t: any(a <= t < b for a, b in spans)
        hours = sum(b - a for a, b in spans) / 3600
        readings = [v for t, v in spo2 if hit(t)]
        if readings:
            print(f"  {stage}: {hours:.2f} h, {np.mean(readings):.1f}%, {sum(hit(low[0]) for _, low in four) / hours:.1f}/h")
if watch:
    print("Breathing disturbances (Apple's result):", {True: "elevated", False: "not elevated"}.get(watch.get("hasElevatedDisturbances"), "none"))
