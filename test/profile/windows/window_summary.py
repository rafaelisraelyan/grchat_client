"""Summarize synthetic Windows profiles without using the desktop or logs.

Usage: python -B test/profile/windows/window_summary.py <numeric-evidence-folder>
"""
import bisect
import collections
import hashlib
import json
import math
from pathlib import Path
import statistics
import sys

ROOT = Path(sys.argv[1]) if len(sys.argv) > 1 else Path.cwd()
SCENES = ('switch', 'resize', 'historyLoad', 'history', 'mediaLoad', 'media')


def read(name):
    return json.loads((ROOT / name).read_text(encoding="utf-8-sig"))


def write(name, data):
    text = json.dumps(data, ensure_ascii=False, indent=2)
    (ROOT / name).write_text(text, encoding="utf-8")


def sha(name):
    return hashlib.sha256((ROOT / name).read_bytes()).hexdigest()


def time_stats(microseconds):
    values = sorted(microseconds)
    if not values:
        return {'n': 0}
    out = {'n': len(values), 'maximumMs': round(values[-1] / 1000, 4)}
    for p in (50, 95, 99):
        index = math.ceil(len(values) * p / 100) - 1
        out[f'p{p}Ms'] = round(values[index] / 1000, 4)
    return out


def frames(profile, scene):
    # Half-open intervals by build start. Seed, warm-up, soak and idle do not
    # participate in the R3.2.2 / R3.2.3 combined comparison.
    if scene == 'combined':
        return [r for s in SCENES for r in frames(profile, s)]
    marks = profile['marks']
    begin = marks[scene]
    end = min(m for m in marks.values() if m > begin)
    return [f for f in profile['frames'] if begin <= f[0] < end]


def stage(rows, hz):
    if not rows:
        raise ValueError('Missing expected frame timings')
    n = len(rows)
    misses = sum(max(r[1], r[2]) * 60 > 1000000 for r in rows)
    return dict(
        n=n,
        miss60=misses,
        pct60=round(100 * misses / n, 4),
        over2x=sum(max(r[1:3]) * 30 > 1000000 for r in rows),
        over3x=sum(max(r[1:3]) * 20 > 1000000 for r in rows),
        missDisplay=sum(max(r[1:3]) * hz > 1000000 for r in rows),
        missSpan60=sum(r[3] * 60 > 1000000 for r in rows),
        missBuild60=sum(r[1] * 60 > 1000000 for r in rows),
        missRaster60=sum(r[2] * 60 > 1000000 for r in rows),
        build=time_stats(r[1] for r in rows),
        raster=time_stats(r[2] for r in rows),
        span=time_stats(r[3] for r in rows),
        stage=time_stats(max(r[1:3]) for r in rows),
    )


def correlate(r, n):
    freq = n['qpcFrequency']
    # Pair QueryPerformanceCounter with the midpoint of the two Dart clock
    # readings surrounding it. The bracket width bounds our uncertainty.
    origin = statistics.median(
        (a + b) / 2 - q * 1e6 / freq for a, q, b in r['qpc']
    )
    ev = sorted(n['events'])
    samples = {x[0]: x for x in n['samples']}
    first, last = samples[9001], samples[9002]
    wm = [e for e in ev if e[2] == 5]
    durations = [(e[1] - e[0]) * 1e6 / freq for e in wm]
    # Do not manufacture a pairing if ETW reports overlapping Present calls.
    present = []
    overlap = False
    start = None
    for event in ev:
        if event[2] == 10042:
            overlap |= start is not None
            start = event[0]
        if event[2] == 10043:
            if start is None:
                overlap = True
            else:
                present.append((event[0] - start) * 1e6 / freq)
                start = None
    valid = not overlap and start is None and not n['lost']
    metrics = r['metrics']
    times = [m[0] for m in metrics]
    wm_times = [origin + e[0] * 1e6 / freq for e in wm]
    delays = []
    for t, *_ in metrics:
        i = bisect.bisect_right(wm_times, t) - 1
        if i >= 0:
            delays.append(t - wm_times[i])
    slow = []
    for t, build, raster, span in frames(r, 'resize'):
        if max(build, raster) * 60 <= 1e6:
            continue
        i = bisect.bisect_right(times, t) - 1
        j = bisect.bisect_right(wm_times, t) - 1
        width = round(metrics[i][1] / metrics[i][3]) if i >= 0 else 0
        layout = sum(e[1] for e in r['layout'] if t <= e[0] < t + build)
        paint = sum(e[1] for e in r['paint'] if t <= e[0] < t + build)
        slow.append(dict(
            t=t, width=width, buildUs=build, rasterUs=raster, spanUs=span,
            layoutUs=layout, paintUs=paint,
            lastWMSizeUs=round(durations[j], 1) if j >= 0 else None,
            sinceWMSizeUs=round(t - wm_times[j], 1) if j >= 0 else None,
        ))
    return dict(
        nativeEvents=dict(collections.Counter(e[2] for e in ev)),
        metrics=len(metrics),
        physicalDpi=sorted(set(e[5] for e in wm)),
        widths=r['details']['nativeWidths'],
        qpcSyncWorstUs=max(b - a for a, _, b in r['qpc']),
        etwRequested=r['etwRequested'],
        etw=n['etw'], etwAccepted=n['accepted'], etwLost=n['lost'],
        dxgiPresent=time_stats(present if valid else []),
        dwmResult=first[12], dwmPeriodUs=round(first[13] * 1e6 / freq, 3),
        dwmRefreshDelta=last[14] - first[14],
        dwmDisplayedDelta=last[15] - first[15],
        setupDurationMs=round((r['marks']['seed'] - r['marks']['resize']) / 1000, 2),
        wmSize=time_stats(durations),
        sizeCall=time_stats(b - a for a, b, *_ in r['sizeCalls']),
        lastWMSizeToMetrics=time_stats(delays),
        layout=time_stats(e[1] for e in r['layout']),
        paint=time_stats(e[1] for e in r['paint']),
        slowLayoutCount=sum(s['layoutUs'] > 1e6 / 60 for s in slow),
        slowPaintCount=sum(s['paintUs'] > 1e6 / 60 for s in slow),
        slow=slow,
    )


def memory(x, n):
    native = {s[0]: s for s in n['samples']}
    samples = []
    for m in x['memory']:
        s = native[m['index']]
        samples.append(dict(
            m, ws=s[2], private=s[3], gdi=s[5], user=s[6], handles=s[4],
            heapCount=s[7], adapters=s[8], gpuLocal=s[9], gpuNonLocal=s[10],
            heapOK=bool(s[21]), nativeDefaultUsed=s[22] if s[21] else None,
            nativeDefaultCommitted=s[23] if s[21] else None,
        ))
    rss = [r[1] for r in x['rss']]
    steady = [s for s in samples if 20 <= s['index'] <= x['cycles']]

    def growth(key):
        if len(steady) < 2 or any(s.get(key) is None for s in steady):
            return None
        values = [s[key] for s in steady]
        return dict(start=values[0], end=values[-1], delta=values[-1] - values[0],
                    min=min(values), max=max(values))

    keys = (
        'ws', 'private', 'heapUsage', 'heapCapacity', 'externalUsage',
        'nativeDefaultUsed', 'nativeDefaultCommitted', 'handles', 'gdi', 'user',
        'heapCount', 'gpuLocal', 'gpuNonLocal', 'images', 'imageBytes',
        'imagesLive', 'imagesPending', 'fileCount', 'fileBytes',
    )
    return dict(
        cycles=x['cycles'],
        first20MiB=round(statistics.mean(rss[:20]) / 2**20, 2),
        last20MiB=round(statistics.mean(rss[-20:]) / 2**20, 2),
        allIntervals=[round(statistics.mean(rss[i:i + 20]) / 2**20, 2)
                      for i in range(0, len(rss), 20)],
        sampled20ToLast={k: growth(k) for k in keys},
        samples=samples,
    )


def valid_run(meta, r):
    # Report every run. Only matched runs without overlapping builds or active
    # parallel clients are admitted to the combined comparison.
    if r['errors'] or r['fixture'] != 'local-synthetic':
        raise ValueError('Unexpected fixture or runtime errors')
    details = r['details']
    if details['nativeWidths'] < 20 or len(r['sizeCalls']) != 96:
        raise ValueError('Missing resize steps')
    if meta['cycles'] > 1:
        if details['c:routes'] != 1000 or details['c:journal'] < 30:
            raise ValueError('Unexpected history or feed')
        if details['history distance'] <= 15900 or details['media distance'] <= 1000:
            raise ValueError('Insufficient scrolling')
        if len(r['rss']) != meta['cycles']:
            raise ValueError('Missing navigation cycles')
    return not (
        meta['diagnostic'] or meta['buildOverlap'] or meta['otherChanged']
        or meta['otherCpu'] > 0.01 * meta['seconds'] + 0.03
    )


def summarize():
    variants = collections.defaultdict(list)
    results = {}
    for path in sorted(ROOT.glob('*.meta.json')):
        name = path.name.removesuffix('.meta.json')
        variant = name.split('-')[0]
        meta = read(path.name)
        if meta['exitCode']:
            raise ValueError(f'Failed run {name}')
        if meta['cycles'] == 0:
            continue
        r = read(name + '.json')
        n = read(name + '.native.json')
        clean = valid_run(meta, r)
        record = results[name] = dict(
            clean=clean, meta=meta, coldMs=r['coldMs'], details=r['details'],
            resize=stage(frames(r, 'resize'), r['hz']), correlation=correlate(r, n),
        )
        if meta['cycles'] > 1:
            record['combined'] = stage(frames(r, 'combined'), r['hz'])
        if r['memory']:
            record['memory'] = memory(r, n)
        if meta['cycles'] == 4 and clean and not meta['trace']:
            variants[variant].append((name, r))
        y = record['resize']
        c = record['correlation']
        print(name, 'clean', clean, 'resize', y['miss60'], y['n'],
              'build/raster', y['missBuild60'], y['missRaster60'],
              'native P95', c['wmSize'].get('p95Ms'), 'layout',
              c['layout'].get('p95Ms'), 'slowLayout', c['slowLayoutCount'])
    summary = {}
    for version, runs in variants.items():
        name, first = runs[0]
        if len({results[n]['meta']['appSha256'] for n, _ in runs}) != 1:
            raise ValueError('Different application hashes within one variant')
        if len({results[n]['meta']['exeSha256'] for n, _ in runs}) != 1:
            raise ValueError('Different native runners within one variant')
        if len({(r['hz'], r['dpr'], tuple(r['details']['size'])) for _, r in runs}) != 1:
            raise ValueError('Different display settings')
        scenes = {
            s: stage([f for _, r in runs for f in frames(r, s)], first['hz'])
            for s in ('combined', *SCENES)
        }
        summary[version] = dict(runs=[n for n, _ in runs], scenes=scenes)
        for key in ('combined', 'resize'):
            a = scenes[key]
            print(version, key, a['miss60'], a['n'], a['pct60'], a['stage'])
    write('timings.json', results)
    write('comparison.json', summary)
    return results, summary


if __name__ == '__main__':
    summarize()
