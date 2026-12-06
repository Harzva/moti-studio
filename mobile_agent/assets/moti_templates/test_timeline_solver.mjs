// node --test suite for the Moti pre-flight timeline solver.
// Run: PATH="/Users/mac/.local/bin:$PATH" node --test mobile_agent/assets/moti_templates/test_timeline_solver.mjs
// Set MOTI_WRITE_BUNDLE=1 to regenerate timeline_solver.js from timeline_solver.mjs.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, writeFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';
import vm from 'node:vm';
import os from 'node:os';
import {
  closestTimes, repairMotionTimeline, validateMotionTimeline, assertCreativePreserved, TIME_FIELDS,
} from './timeline_solver.mjs';

const here = dirname(fileURLToPath(import.meta.url));
const modulePath = join(here, 'timeline_solver.mjs');
const bundlePath = join(here, 'timeline_solver.js');

export function browserBundleFrom(source) {
  const names = [...source.matchAll(/^export (?:function|const) (\w+)/gm)].map((match) => match[1]);
  const body = source
    .replace(/^export (function|const) /gm, '$1 ')
    .split('\n').map((line) => (line ? `  ${line}` : line)).join('\n')
    .trimEnd();
  return [
    '// GENERATED from timeline_solver.mjs. Do not edit by hand.',
    '// Regenerate: MOTI_WRITE_BUNDLE=1 node --test mobile_agent/assets/moti_templates/test_timeline_solver.mjs',
    '// Usage in a WebView: <script src="timeline_solver.js"></script> then window.MotiTimelineSolver.repairMotionTimeline(plan).',
    '(function (root, factory) {',
    '  var api = factory();',
    "  if (typeof module === 'object' && module && module.exports) module.exports = api;",
    '  if (root) root.MotiTimelineSolver = api;',
    "})(typeof globalThis !== 'undefined' ? globalThis : typeof window !== 'undefined' ? window : this, function () {",
    "  'use strict';",
    body,
    '',
    `  return Object.freeze({ ${names.join(', ')} });`,
    '});',
    '',
  ].join('\n');
}

const expectedBundle = browserBundleFrom(readFileSync(modulePath, 'utf8'));
if (process.env.MOTI_WRITE_BUNDLE === '1') writeFileSync(bundlePath, expectedBundle);

function loadBrowserSolver() {
  const context = vm.createContext({ performance, console });
  context.window = context;
  vm.runInContext(readFileSync(bundlePath, 'utf8'), context, { filename: 'timeline_solver.js' });
  return context.window.MotiTimelineSolver;
}

const launchPlan = () => ({
  version: 1,
  unit: 'second',
  fps: 30,
  duration: 6,
  palette: { background: '#0f1115', accent: '#ff7a45' },
  shots: [
    { id: 'hook', title: 'Meet Lumen', subtitle: 'Light that follows you', accent: '#ff7a45',
      camera: 'push', motion: 'rise', copy: { cta: 'Start free' }, start: 0, end: 2.2 },
    { id: 'detail', title: 'Built to last', subtitle: 'Aluminium body', accent: '#7aa2ff',
      camera: 'orbit', motion: 'slide', start: 1.8, end: 4.1 },
    { id: 'close', title: 'Available today', subtitle: 'Free shipping', accent: '#3ddc97',
      camera: 'hold', motion: 'fade', start: 4.4, end: 6.7 },
  ],
});

const strip = ({ elapsedMs, ...rest }) => rest;
// Wall-clock samples are only trusted when the host is not saturated by other jobs.
const overloaded = () => os.loadavg()[0] > os.cpus().length * 2;

test('bundle timeline_solver.js is generated from timeline_solver.mjs', () => {
  assert.equal(readFileSync(bundlePath, 'utf8'), expectedBundle,
    'timeline_solver.js drifted; regenerate with MOTI_WRITE_BUNDLE=1');
});

test('closestTimes is the v4 monotone-queue shortest path', () => {
  const targets = [0, 50, 90, 140];
  const fit = closestTimes([[0, 0], [0, 200], [0, 200], [200, 200]], [[40, 80], [40, 80], [40, 80]],
    (i, v) => (i < targets.length ? (v - targets[i]) ** 2 : 0));
  assert.equal(fit.times[0], 0);
  assert.equal(fit.times.at(-1), 200);
  for (let i = 1; i < fit.times.length; i++) {
    const step = fit.times[i] - fit.times[i - 1];
    assert.ok(step >= 40 && step <= 80, `step ${step}`);
  }
  // Brute force agrees on the optimum.
  let best = Infinity;
  for (let a = 40; a <= 80; a++) for (let b = a + 40; b <= a + 80; b++) {
    const c = 200 - b;
    if (c < 40 || c > 80) continue;
    best = Math.min(best, (a - 50) ** 2 + (b - 90) ** 2 + (200 - 140) ** 2);
  }
  assert.equal(fit.score, best);
  assert.equal(closestTimes([[0, 0], [5, 4]], [[1, 1]], () => 0), null, 'empty window is infeasible');
  assert.equal(closestTimes([[0, 0], [0, 10]], [[6, 5]], () => 0), null, 'inverted span is infeasible');
});

test('valid timeline passes untouched with zero edits', () => {
  const plan = { unit: 'second', fps: 30, duration: 6, shots: [
    { id: 'a', title: 'One', start: 0, end: 2 }, { id: 'b', title: 'Two', start: 2, end: 6 }] };
  const result = repairMotionTimeline(plan);
  assert.equal(result.accepted, true);
  assert.equal(result.baselineAccepted, true);
  assert.deepEqual(result.baselineErrors, []);
  assert.deepEqual(result.edits, []);
  assert.equal(result.plan, plan);
  assert.equal(result.score, 0);
  assert.equal(result.creativePreserved, true);
});

test('repairs overlap, gap and out-of-bounds seconds timeline on the fps grid', () => {
  const plan = launchPlan();
  const before = JSON.stringify(plan);
  const result = repairMotionTimeline(plan);
  assert.equal(JSON.stringify(plan), before, 'input plan is never mutated');
  assert.equal(result.baselineAccepted, false);
  assert.deepEqual(result.baselineErrors, ['OVERLAP 2', 'OUT_OF_BOUNDS 3', 'GAP 3', 'FINAL_FRAME']);
  assert.equal(result.accepted, true);
  assert.equal(result.creativePreserved, true);
  assert.equal(result.clockUnit, 'second');
  const shots = result.plan.shots;
  assert.equal(shots[0].start, 0);
  assert.equal(shots.at(-1).end, 6);
  for (let i = 1; i < shots.length; i++) assert.equal(shots[i].start, shots[i - 1].end);
  for (const shot of shots) {
    assert.ok(shot.end - shot.start >= 0.5 - 1e-9);
    for (const value of [shot.start, shot.end]) assert.ok(Math.abs(value * 30 - Math.round(value * 30)) < 1e-3);
  }
  assert.deepEqual(validateMotionTimeline(result.plan).errors, []);
  assert.equal(result.edits.length, 3);
  assert.deepEqual(result.edits[2], { shot: 3, originalShot: 3, id: 'close', from: [4.4, 6.7], to: [shots[2].start, 6] });
  assert.ok(typeof result.score === 'number' && result.score > 0);
});

test('every creative field survives the repair byte-for-byte', () => {
  const plan = launchPlan();
  const { plan: repaired } = repairMotionTimeline(plan);
  const creative = (shot) => Object.fromEntries(Object.entries(shot).filter(([k]) => !TIME_FIELDS.includes(k)));
  repaired.shots.forEach((shot, i) => assert.deepEqual(creative(shot), creative(plan.shots[i])));
  assert.deepEqual(repaired.palette, plan.palette);
  for (const key of ['title', 'subtitle', 'camera', 'motion', 'accent']) {
    assert.deepEqual(repaired.shots.map((s) => s[key]), plan.shots.map((s) => s[key]));
  }
  assert.deepEqual(repaired.shots[0].copy, { cta: 'Start free' });
});

test('assertCreativePreserved throws when a creative field changes', () => {
  const plan = launchPlan();
  const tampered = { ...plan, shots: plan.shots.map((s, i) => (i === 1 ? { ...s, title: 'Changed' } : s)) };
  assert.throws(() => assertCreativePreserved(plan, tampered), /Creative fields changed/);
  const palette = { ...plan, palette: { background: '#000' } };
  assert.throws(() => assertCreativePreserved(plan, palette), /Creative fields changed/);
  const retimed = { ...plan, shots: plan.shots.map((s) => ({ ...s, start: 0, end: 1 })) };
  assert.equal(assertCreativePreserved(plan, retimed), true);
});

test('frame clock repairs integer start/end with min and max shot durations', () => {
  const plan = { frames: 180, fps: 30, shots: [
    { id: 'a', scene: 'intro', start: 0, end: 10 },
    { id: 'b', scene: 'body', start: 12, end: 150, maxDuration: 90 },
    { id: 'c', scene: 'end', start: 150, end: 200 }] };
  const result = repairMotionTimeline(plan, { minShotFrames: 24 });
  assert.equal(result.clockUnit, 'frame');
  assert.ok(result.baselineErrors.includes('SHOT_SPAN 1 got 10'));
  assert.ok(result.baselineErrors.includes('OUT_OF_BOUNDS 3'));
  assert.equal(result.accepted, true);
  const spans = result.plan.shots.map((s) => s.end - s.start);
  assert.ok(spans.every((span) => span >= 24 && Number.isInteger(span)));
  assert.ok(spans[1] <= 90);
  assert.equal(result.plan.shots.at(-1).end, 180);
  assert.equal(result.plan.shots[1].maxDuration, 90, 'constraint fields are preserved too');
});

test('beat clock snaps cuts to the stride grid with bounded spacing', () => {
  const plan = { clock: 'beat', bpm: 124, stride: 4, spacing: [4, 12], totalBeats: 40, shots: [
    { scene: 'open', lens: 'wide', impact: 'soft', atBeat: 1 },
    { scene: 'tempo', lens: 'detail', impact: 'snap', atBeat: 3 },
    { scene: 'tracks', lens: 'spread', impact: 'lift', atBeat: 30 }] };
  const result = repairMotionTimeline(plan);
  assert.equal(result.clockUnit, 'beat');
  assert.ok(result.baselineErrors.includes('FIRST_BEAT'));
  assert.equal(result.accepted, true);
  assert.deepEqual(result.plan.shots.map((s) => s.atBeat), [0, 12, 24]);
  assert.deepEqual(result.plan.shots.map((s) => s.lens), ['wide', 'detail', 'spread']);
  assert.equal(result.plan.bpm, 124);
  assert.deepEqual(validateMotionTimeline(result.plan).errors, []);
});

test('infeasible timelines are rejected without touching the plan', () => {
  const plan = { unit: 'second', fps: 30, duration: 2, shots: Array.from({ length: 5 }, (_, i) => (
    { id: `s${i}`, title: `Shot ${i + 1}`, start: i, end: i + 1 })) };
  const result = repairMotionTimeline(plan);
  assert.equal(result.accepted, false);
  assert.equal(result.errors[0], 'NO_FEASIBLE_TIMELINE');
  assert.match(result.errors[1], /^MIN_DURATIONS_EXCEED_TOTAL need 2.5 have 2$/);
  assert.equal(result.plan, plan);
  assert.deepEqual(result.edits, []);
  assert.equal(result.score, null);
  assert.equal(result.creativePreserved, true);

  const tooShort = repairMotionTimeline({ frames: 300, shots: [
    { start: 0, end: 50, maxDuration: 60 }, { start: 50, end: 100, maxDuration: 60 }] });
  assert.equal(tooShort.accepted, false);
  assert.match(tooShort.errors[1], /^MAX_DURATIONS_BELOW_TOTAL/);

  const beats = repairMotionTimeline({ clock: 'beat', stride: 4, spacing: [8, 8], totalBeats: 8,
    shots: [{ atBeat: 0 }, { atBeat: 4 }, { atBeat: 8 }] });
  assert.equal(beats.accepted, false);
  assert.match(beats.errors[1], /^MIN_SPACING_EXCEEDS_TOTAL/);
});

test('schema problems are reported, not thrown', () => {
  for (const [input, code] of [[null, 'SCHEMA plan.shots'], [{}, 'SCHEMA plan.shots'],
    [{ shots: [] }, 'NO_SHOTS'], [{ shots: [{ start: 0, end: 1 }, 'x'] }, 'SHOT_SCHEMA 2']]) {
    const result = repairMotionTimeline(input);
    assert.equal(result.accepted, false);
    assert.deepEqual(result.errors, [code]);
  }
  const missing = repairMotionTimeline({ unit: 'second', fps: 30, duration: 4, shots: [
    { title: 'A', start: 0, end: 2 }, { title: 'B', start: 2 }] });
  assert.ok(missing.baselineErrors.includes('MISSING_TIME 2'));
  assert.equal(missing.accepted, true);
  assert.equal(missing.plan.shots[1].end, 4);
});

test('sortByStart moves whole shot records and reports the original index', () => {
  const plan = { unit: 'second', fps: 30, duration: 6, shots: [
    { id: 'late', title: 'Later', start: 3, end: 6 }, { id: 'early', title: 'Earlier', start: 0, end: 3 }] };
  const result = repairMotionTimeline(plan, { sortByStart: true });
  assert.equal(result.accepted, true);
  assert.deepEqual(result.plan.shots.map((s) => [s.id, s.title, s.start, s.end]),
    [['early', 'Earlier', 0, 3], ['late', 'Later', 3, 6]]);
  assert.deepEqual(result.edits.map((e) => [e.shot, e.originalShot]), [[1, 2], [2, 1]]);
  assert.equal(result.creativePreserved, true);
});

test('repair is deterministic', () => {
  const runs = Array.from({ length: 5 }, () => strip(repairMotionTimeline(launchPlan())));
  for (const run of runs) assert.deepEqual(run, runs[0]);
});

test('repairs a 30 s, 60 fps, 24-shot timeline in under 5 ms', () => {
  const shots = Array.from({ length: 24 }, (_, i) => ({ id: `s${i}`, title: `Shot ${i + 1}`,
    accent: i % 2 ? '#ff7a45' : '#7aa2ff', start: i * 1.25 + (i % 3 ? 0.13 : -0.21), end: (i + 1) * 1.25 + 0.4 }));
  const plan = { unit: 'second', fps: 60, duration: 30, shots };
  // The first few calls run in the bytecode interpreter; the director shell repairs repeatedly in one session.
  for (let i = 0; i < 8; i++) repairMotionTimeline(plan);
  const cpuBefore = process.cpuUsage();
  const times = Array.from({ length: 20 }, () => repairMotionTimeline(plan));
  const cpu = process.cpuUsage(cpuBefore);
  for (const result of times) {
    assert.equal(result.accepted, true);
    assert.equal(result.creativePreserved, true);
  }
  // CPU time is immune to scheduler contention on a busy host; it is the hard gate.
  const cpuMsPerRun = (cpu.user + cpu.system) / 1000 / times.length;
  assert.ok(cpuMsPerRun < 5, `cpu ${cpuMsPerRun.toFixed(3)} ms per repair`);
  const sorted = times.map((r) => r.elapsedMs).sort((a, b) => a - b);
  assert.ok(sorted[10] < 5 || overloaded(), `wall median ${sorted[10]} ms`);
});

test('a typical 6 s director timeline repairs in under 5 ms', () => {
  const cpuBefore = process.cpuUsage();
  const runs = Array.from({ length: 20 }, () => repairMotionTimeline(launchPlan()));
  const cpu = process.cpuUsage(cpuBefore);
  for (const result of runs) {
    assert.equal(result.accepted, true);
    assert.ok(result.elapsedMs < 5 || overloaded(), `${result.elapsedMs} ms`);
  }
  assert.ok((cpu.user + cpu.system) / 1000 / runs.length < 5);
});

test('browser bundle exposes window.MotiTimelineSolver with identical results', () => {
  const solver = loadBrowserSolver();
  assert.equal(typeof solver.repairMotionTimeline, 'function');
  assert.equal(typeof solver.closestTimes, 'function');
  assert.equal(solver.SOLVER_VERSION, 'moti.timeline-solver.v1');
  const fixtures = [launchPlan(),
    { frames: 180, shots: [{ start: 0, end: 10 }, { start: 12, end: 150 }, { start: 150, end: 200 }] },
    { clock: 'beat', stride: 4, spacing: [4, 12], totalBeats: 40, shots: [{ atBeat: 1 }, { atBeat: 30 }] },
    { unit: 'second', fps: 30, duration: 1, shots: [{ start: 0, end: 1 }, { start: 1, end: 2 }, { start: 2, end: 3 }] }];
  for (const plan of fixtures) {
    const fromModule = strip(repairMotionTimeline(plan));
    const fromBrowser = strip(solver.repairMotionTimeline(plan));
    assert.deepEqual(JSON.parse(JSON.stringify(fromBrowser)), JSON.parse(JSON.stringify(fromModule)));
  }
});
