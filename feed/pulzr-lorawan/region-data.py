#!/usr/bin/env python3
"""Build the data pulzr-lora-region decides a gateway's region plan with.

    region-data.py <countries.geojson> <frequency-plans.yml> <out-dir>

Two upstream sources, pinned and checksummed by `fetch`, converted here and
never edited by hand:

- Natural Earth's 1:50m admin-0 countries (public domain): which country a
  position is in. Written as <out>/countries/index.json, one
  [code, west, south, east, north] per country, and <out>/countries/<code>.json,
  its polygons, each a list of rings as flat [lon, lat, lon, lat, ...]. A
  gateway reads the index and only the files whose box holds its position.
- The Things Network's lorawan-frequency-plans index (Apache-2.0): which
  LoRaWAN plans each country allows, from the LoRa Alliance's Regional
  Parameters. Written as <out>/plans.json, {code: [plan, ...]}.

Rings are simplified to 0.01 degrees (about a kilometre), which is far finer
than a country border needs to be for choosing a radio plan and keeps the
data a few hundred kilobytes on flash.
"""

import json
import os
import re
import sys

TOLERANCE = 0.01

# TTN's band ids, as the plan names the console, the region directories and
# concentratord use. Drafts and vendor-custom bands are left out: nothing
# here drives them.
BANDS = {
    'EU_863_870': 'EU868',
    'US_902_928': 'US915',
    'AU_915_928': 'AU915',
    'AS_923': 'AS923',
    'AS_923_2': 'AS923_2',
    'AS_923_3': 'AS923_3',
    'AS_923_4': 'AS923_4',
    'IN_865_867': 'IN865',
    'KR_920_923': 'KR920',
    'RU_864_870': 'RU864',
    'CN_470_510': 'CN470',
    'EU_433': 'EU433',
}


def simplify(points, tolerance):
    """Douglas-Peucker on one ring, iteratively, first and last point kept."""
    if len(points) < 4:
        return points
    keep = [False] * len(points)
    keep[0] = keep[-1] = True
    stack = [(0, len(points) - 1)]
    while stack:
        first, last = stack.pop()
        (ax, ay), (bx, by) = points[first], points[last]
        dx, dy = bx - ax, by - ay
        norm = (dx * dx + dy * dy) ** 0.5
        worst, index = 0.0, None
        for i in range(first + 1, last):
            px, py = points[i]
            if norm == 0:
                d = ((px - ax) ** 2 + (py - ay) ** 2) ** 0.5
            else:
                d = abs(dy * px - dx * py + bx * ay - by * ax) / norm
            if d > worst:
                worst, index = d, i
        if index is not None and worst > tolerance:
            keep[index] = True
            stack.append((first, index))
            stack.append((index, last))
    return [p for p, k in zip(points, keep) if k]


def num(v):
    """0.01 degrees, and no '.0' on a whole number: a few percent of the file."""
    v = round(v, 2)
    return int(v) if v == int(v) else v


def ring(coords):
    points = simplify([(float(x), float(y)) for x, y, *_ in coords], TOLERANCE)
    flat, last = [], None
    for x, y in points:
        p = (num(x), num(y))
        if p != last:
            flat.extend(p)
            last = p
    # A ring is at least a triangle and closed: four points, eight numbers.
    return flat if len(flat) >= 8 else None


def countries(path, out):
    with open(path, encoding='utf-8') as f:
        features = json.load(f)['features']
    shapes = {}
    for feature in features:
        props = feature['properties']
        # _EH carries the codes the plain field leaves as -99 (France, Norway).
        code = props.get('ISO_A2_EH') or props.get('ISO_A2') or ''
        if not re.fullmatch(r'[A-Z]{2}', code):
            continue
        geometry = feature['geometry']
        polygons = geometry['coordinates'] if geometry['type'] == 'MultiPolygon' else [geometry['coordinates']]
        for polygon in polygons:
            rings = [r for r in (ring(c) for c in polygon) if r]
            # A hole without its outline means nothing; a dropped outline drops the polygon.
            if rings and ring(polygon[0]):
                shapes.setdefault(code, []).append(rings)

    os.makedirs(os.path.join(out, 'countries'), exist_ok=True)
    index = []
    for code in sorted(shapes):
        xs = [v for poly in shapes[code] for v in poly[0][0::2]]
        ys = [v for poly in shapes[code] for v in poly[0][1::2]]
        index.append([code, min(xs), min(ys), max(xs), max(ys)])
        with open(os.path.join(out, 'countries', f'{code}.json'), 'w', encoding='utf-8') as f:
            json.dump(shapes[code], f, separators=(',', ':'))
    with open(os.path.join(out, 'countries', 'index.json'), 'w', encoding='utf-8') as f:
        json.dump(index, f, separators=(',', ':'))
    return len(index)


def plans(path, out):
    """The index's entries are flat: `- id:` starts one, and its `band-id` and
    `country-codes: [a, b]` lines follow. Read line by line so the build needs
    no YAML parser."""
    allowed, band = {}, None
    with open(path, encoding='utf-8') as f:
        for line in f:
            if line.startswith('- '):
                band = None
            m = re.match(r'\s*-?\s*band-id:\s*(\S+)', line)
            if m:
                band = BANDS.get(m.group(1))
            m = re.match(r'\s*country-codes:\s*\[(.*)\]', line)
            if m and band:
                for code in m.group(1).split(','):
                    code = code.strip().upper()
                    if re.fullmatch(r'[A-Z]{2}', code):
                        allowed.setdefault(code, set()).add(band)
    with open(os.path.join(out, 'plans.json'), 'w', encoding='utf-8') as f:
        json.dump({k: sorted(v) for k, v in sorted(allowed.items())}, f, separators=(',', ':'))
    return len(allowed)


def main():
    if len(sys.argv) != 4:
        sys.exit(__doc__)
    geojson, index, out = sys.argv[1:]
    os.makedirs(out, exist_ok=True)
    n = countries(geojson, out)
    m = plans(index, out)
    # A truncated download would otherwise ship a map of half the world. The
    # test's three-country fixture sets the floor to zero.
    least = [int(v) for v in os.environ.get('REGION_DATA_MINIMUM', '200,60').split(',')]
    if n < least[0] or m < least[1]:
        sys.exit(f'region-data: only {n} countries and {m} plan entries; refusing a partial table')
    print(f'region-data: {n} countries, plans for {m}')


if __name__ == '__main__':
    main()
