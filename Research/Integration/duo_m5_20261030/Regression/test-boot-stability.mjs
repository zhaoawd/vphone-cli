import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';

for (const restoreExit of [0, 17]) {
    test(`cold boot batch with restore exit ${restoreExit}`, t => {
        const root = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'boot-stability-')));
        t.after(() => fs.rmSync(root, { recursive: true, force: true }));
        const reg = path.join(root, 'Research/Integration/test/Regression');
        const baseline = path.join(root, '.build/overall-port-20261116/cold-run.baseline');
        const out = path.join(root, '.build/results');
        fs.mkdirSync(reg, { recursive: true });
        fs.mkdirSync(baseline, { recursive: true });
        fs.writeFileSync(path.join(baseline, 'device.json'), '{}');
        fs.copyFileSync(new URL('./boot-stability.zsh', import.meta.url), path.join(reg, 'boot-stability.zsh'));
        fs.writeFileSync(path.join(reg, 'overall-runtime.zsh'), `set -eu
cold=$(mktemp -d "$FIXTURE_ROOT/.build/overall-port-20261116/cold-run.XXXXXXXX")
print -r -- "$cold"
mkdir "$cold/first-pose"
touch "$cold/first-pose/summary.json" "$cold/observations-complete"
for attempt in {1..500}; do
    if [[ -e "$cold/stop" ]]; then touch "$cold/shutdown-complete"; exit 0; fi
    sleep 0.02
done
exit 3
`);
        fs.writeFileSync(path.join(reg, 'patch-port-runtime-restore.mjs'), `process.exit(${restoreExit});\n`);
        fs.writeFileSync(path.join(reg, 'lsof'), '#!/bin/zsh\nexit 1\n', { mode: 0o755 });
        const result = spawnSync('zsh', [path.join(reg, 'boot-stability.zsh'), out, baseline], {
            env: { ...process.env, FIXTURE_ROOT: root, PATH: reg + ':' + process.env.PATH }, encoding: 'utf8', timeout: 30000,
        });
        assert.ifError(result.error);
        assert.equal(result.status, restoreExit ? 1 : 0, result.stderr);
        const attempts = fs.readFileSync(path.join(out, 'results.tsv'), 'utf8').trimEnd().split('\n').slice(1);
        assert.equal(attempts.length, restoreExit ? 1 : 3);
        assert.equal(fs.readdirSync(out).filter(name => /^attempt-\d+\.log$/.test(name)).length, attempts.length);
        for (const [index, line] of attempts.entries()) {
            const [attempt, cold, driver, restore, pose] = line.split('\t');
            assert.deepEqual([attempt, driver, restore, pose], [String(index + 1), '0', String(restoreExit), 'passed']);
            assert(fs.existsSync(path.join(cold, 'shutdown-complete')));
            assert(fs.existsSync(path.join(out, `handles-after-${attempt}.txt`)));
        }
        assert.equal(fs.readFileSync(path.join(out, 'failed-attempts.txt'), 'utf8').trim(), restoreExit ? '1' : '0');
    });
}
