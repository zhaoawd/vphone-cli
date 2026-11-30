#!/bin/zsh
# Compare native counter pages inside the opaque cover window on six recorded Safari boots.
set -euo pipefail
reg=${0:a:h}
lab=${1:?Expected directory containing direct-gate.json and direct-ready-gate.json}
reader=${2:?Expected compiled F5AnimationFrames}
out=${3:?Expected a new output directory}
mkdir "$out"
print -r -- '{"trials":[]}' > "$out/references-only.json"
for group in direct direct-ready; do
    node "$reg/f5-pre-release-pages.mjs" "$lab/$group-gate.json" "$reader" "$out/references-only.json" > "$out/$group.json"
done
node --input-type=module - "$out" <<'JS'
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
const read = name => JSON.parse(fs.readFileSync(path.join(process.argv[2], name + '.json')));
const direct = read('direct'), early = read('direct-ready');
assert.equal(direct.component, '36806b4584c60e2504e167eba398b22909017edf658d735a46b3f6b5000739ed');
assert.equal(early.component, '2d6c9f64e8d11ef0cafd3a4f20bb20ee2e037861bf086286c340ac198f177eb4');
const rows = [...direct.rows, ...early.rows];
assert.equal(new Set(rows.map(r=>r.boot)).size, 6);
function groupByBoot(rows) {
    const groups = new Map();
    for (const row of rows) {
        if (!groups.has(row.boot)) groups.set(row.boot, []);
        groups.get(row.boot).push(row);
    }
    return groups;
}
for (const group of [direct,early]) {
    const byBoot = groupByBoot(group.rows);
    assert.equal(byBoot.size, 3);
    for (const trials of byBoot.values()) assert.deepEqual(trials.map(t=>t.trial).sort(), ['0-1-open','0-2-open','0-3-open']);
    assert.ok(group.rows.every(r=>r.home===0 && r.scanned>0));
}
const pairs = direct.rows.flatMap(r=>r.pairs);
assert.equal(direct.rows.flatMap(r=>r.pre).length, 20);
assert.equal(pairs.length, 10);
assert.deepEqual(pairs.filter(([a,b])=>a!==b), [[203,204]]);
assert.ok(direct.rows.every(r=>r.reversals.length===0));
assert.ok(early.rows.every(r=>r.pre.length===0 && r.innerSubmissions===2));
assert.equal(early.rows.flatMap(r=>r.reversals).length, 5);
// Readable post-release images in these boots control for an empty pre-release window.
for (const trials of groupByBoot(early.rows).values())
    assert.ok(trials.some(r=>r.post.some(s=>Number.isInteger(s.page))));
console.log('Verified six Safari boots, eighteen openings and the before/after release boundary.');
JS
