// Release ordering, one copy for the console (lib/firmware.uc) and for
// pulzr-firmware, which reach the same decision about a signed image: is it
// older than what this gateway runs? (Audit 4 Dec 2026, G4.)
//
// Whether release a is older than release b: 0.4.0-rc8 < 0.4.0-rc.9 <
// 0.4.0-rc.10 < 0.4.0 < v0.4.1. The pre-release is semver's identifiers,
// numbers compared as numbers and before words, with a word run into a number
// read as two: tags were undotted to 0.4.0-rc8 and are dotted from rc.9, and
// net-api orders them the same way. null when either is not a version, which
// callers treat as older.
const olderThan = function(a, b) {
    const parse = (v) => {
        const m = match(v ?? '', /^v?([0-9]+)\.([0-9]+)\.([0-9]+)(-([0-9A-Za-z.]+))?/);
        if (!m) return null;
        const ids = [];
        for (let part in split(m[5] ?? '', '.'))
            for (let t in (match(part, /[0-9]+|[^0-9]+/g) ?? []))
                push(ids, match(t[0], /^[0-9]+$/) ? int(t[0]) : t[0]);
        return { n: [int(m[1]), int(m[2]), int(m[3])], pre: m[4] != null, ids };
    };
    const x = parse(a), y = parse(b);
    if (!x || !y) return null;
    for (let i = 0; i < 3; i++)
        if (x.n[i] != y.n[i]) return x.n[i] < y.n[i];
    if (x.pre != y.pre) return x.pre;          // a pre-release comes before its release
    for (let i = 0; i < length(x.ids) && i < length(y.ids); i++) {
        const p = x.ids[i], q = y.ids[i];
        if (p === q) continue;
        if (type(p) != type(q)) return type(p) == 'int';   // numbers before words
        return p < q;
    }
    return length(x.ids) < length(y.ids);
};

return { olderThan };
