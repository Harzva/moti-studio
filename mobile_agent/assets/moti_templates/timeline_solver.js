// GENERATED from timeline_solver.mjs. Do not edit by hand.
// Regenerate: MOTI_WRITE_BUNDLE=1 node --test mobile_agent/assets/moti_templates/test_timeline_solver.mjs
// Usage in a WebView: <script src="timeline_solver.js"></script> then window.MotiTimelineSolver.repairMotionTimeline(plan).
(function (root, factory) {
  var api = factory();
  if (typeof module === 'object' && module && module.exports) module.exports = api;
  if (root) root.MotiTimelineSolver = api;
})(typeof globalThis !== 'undefined' ? globalThis : typeof window !== 'undefined' ? window : this, function () {
  'use strict';
  // Moti Studio pre-flight timeline solver (zero dependencies).
  //
  // closestTimes() is a direct port of the monotone-queue shortest path from
  // OpenMotion v4/solve.mjs. repairMotionTimeline() moves only clock fields
  // (start / end / atBeat); every creative field stays with its shot and the
  // repair throws if anything else changes.
  //
  // timeline_solver.js is generated from this file for <script> use in a
  // WebView (window.MotiTimelineSolver). Regenerate with:
  //   MOTI_WRITE_BUNDLE=1 node --test mobile_agent/assets/moti_templates/test_timeline_solver.mjs
  const SOLVER_VERSION = 'moti.timeline-solver.v1';
  const TIME_FIELDS = Object.freeze(['start', 'end', 'atBeat']);

  const EPS = 1e-3;
  const square = (value) => value * value;
  const round6 = (value) => Math.round(value * 1e6) / 1e6;
  const isObject = (value) => value !== null && typeof value === 'object' && !Array.isArray(value);
  const finite = (value) => typeof value === 'number' && Number.isFinite(value);
  const positive = (value, fallback) => (finite(value) && value > 0 ? value : fallback);
  const clock = () => (typeof performance !== 'undefined' && performance.now ? performance.now() : Date.now());

  // Shortest path through an ordered chain. A monotone queue finds the cheapest reachable predecessor for each boundary.
  function closestTimes(ranges, spans, penalty, stride = 1) {
    const windows = ranges.map(([a, b]) => [Math.ceil(a / stride), Math.floor(b / stride)]);
    if (windows.some(([a, b]) => a > b)) return null;
    const size = Math.max(...windows.map(([, b]) => b)) + 1;
    let costs = new Float64Array(size).fill(Infinity);
    const [firstLo, firstHi] = windows[0];
    for (let i = firstLo; i <= firstHi; i++) costs[i] = penalty(0, i * stride);
    const parents = [];
    for (let i = 1; i < windows.length; i++) {
      const [priorLo, priorHi] = windows[i - 1];
      const [lo, hi] = windows[i];
      const [min, max] = spans[i - 1];
      const minStep = Math.ceil(min / stride), maxStep = Math.floor(max / stride);
      if (minStep > maxStep) return null;
      const parent = new Int32Array(size).fill(-1);
      const next = new Float64Array(size).fill(Infinity);
      const queue = new Int32Array(size);
      let head = 0, tail = 0, prior = priorLo;
      for (let t = lo; t <= hi; t++) {
        while (prior <= priorHi && prior <= t - minStep) {
          if (Number.isFinite(costs[prior])) {
            while (tail > head && costs[queue[tail - 1]] > costs[prior]) tail--;
            queue[tail++] = prior;
          }
          prior++;
        }
        while (head < tail && queue[head] < t - maxStep) head++;
        if (head < tail) {
          parent[t] = queue[head];
          next[t] = costs[queue[head]] + penalty(i, t * stride);
        }
      }
      parents.push(parent);
      costs = next;
    }
    const [lo, hi] = windows[windows.length - 1];
    let end = lo;
    for (let t = lo + 1; t <= hi; t++) if (costs[t] < costs[end]) end = t;
    if (!Number.isFinite(costs[end])) return null;
    const score = costs[end];
    const times = [end * stride];
    for (let i = parents.length - 1; i >= 0; i--) {
      end = parents[i][end];
      times.push(end * stride);
    }
    return { times: times.reverse(), score };
  }

  function creativeFields(record) {
    return Object.fromEntries(Object.entries(record).filter(([key]) => !TIME_FIELDS.includes(key)));
  }

  function sameJson(a, b) {
    return JSON.stringify(a) === JSON.stringify(b);
  }

  // Throws when anything except clock fields moved. Returns true otherwise.
  function assertCreativePreserved(original, repaired, order) {
    const top = (plan) => Object.fromEntries(Object.entries(plan).filter(([key]) => key !== 'shots'));
    const ok = sameJson(top(original), top(repaired)) &&
      repaired.shots.length === original.shots.length &&
      repaired.shots.every((shot, i) =>
        sameJson(creativeFields(shot), creativeFields(original.shots[order ? order[i] : i])));
    if (!ok) throw new Error('Creative fields changed during timeline repair');
    return true;
  }

  function isBeatPlan(plan, options) {
    const mode = options.clock ?? plan.clock;
    if (mode === 'beat') return true;
    if (mode === 'frame' || mode === 'second') return false;
    return plan.shots.every((shot) => isObject(shot) && 'atBeat' in shot && !('start' in shot) && !('end' in shot));
  }

  // Frame clock: shots carry [start, end). Values are frames, or seconds snapped to the fps grid.
  function frameConfig(plan, options) {
    const shots = plan.shots;
    const declared = options.unit ?? plan.unit;
    const fractional = shots.some((shot) => [shot.start, shot.end].some((v) => finite(v) && !Number.isInteger(v)));
    const unit = declared === 'second' || declared === 'seconds' || (!declared && fractional) ? 'second' : 'frame';
    const fps = positive(options.fps ?? plan.fps, 30);
    const scale = unit === 'second' ? fps : 1;
    const lastEnd = Math.max(0, ...shots.map((shot) => (finite(shot.end) ? shot.end : 0)));
    let frames = options.totalFrames ?? plan.frames;
    if (!finite(frames)) {
      const duration = options.duration ?? plan.duration;
      frames = finite(duration) ? duration * fps : lastEnd * scale;
    }
    frames = Math.max(0, Math.round(frames));
    const minDefault = unit === 'second'
      ? positive(options.minShotSeconds ?? plan.minShotSeconds, 0.5) * fps
      : positive(options.minShotFrames ?? plan.minShotFrames, 1);
    const maxDefault = unit === 'second'
      ? positive(options.maxShotSeconds ?? plan.maxShotSeconds, frames / fps) * fps
      : positive(options.maxShotFrames ?? plan.maxShotFrames, frames);
    const spanFor = (shot) => {
      const lo = finite(shot.minDuration) ? shot.minDuration * scale : minDefault;
      const hi = finite(shot.maxDuration) ? shot.maxDuration * scale : maxDefault;
      return [Math.max(1, Math.ceil(lo - EPS)), Math.floor(hi + EPS)];
    };
    const toUnit = (frame) => (unit === 'second' ? round6(frame / fps) : frame);
    const onGrid = (frame) => Math.abs(frame - Math.round(frame)) <= EPS;

    const validate = (list) => {
      const errors = [];
      list.forEach((shot, i) => {
        const n = i + 1;
        if (!finite(shot.start) || !finite(shot.end)) { errors.push(`MISSING_TIME ${n}`); return; }
        const a = shot.start * scale, b = shot.end * scale;
        if (!onGrid(a) || !onGrid(b)) errors.push(`OFF_GRID ${n}`);
        if (a < -EPS || b > frames + EPS) errors.push(`OUT_OF_BOUNDS ${n}`);
        const [lo, hi] = spanFor(shot);
        if (b - a < lo - EPS || b - a > hi + EPS) errors.push(`SHOT_SPAN ${n} got ${toUnit(round6(b - a))}`);
        const prev = list[i - 1];
        if (prev && finite(prev.end)) {
          const gap = a - prev.end * scale;
          if (gap > EPS) errors.push(`GAP ${n}`);
          else if (gap < -EPS) errors.push(`OVERLAP ${n}`);
        }
      });
      if (finite(list[0].start) && Math.abs(list[0].start * scale) > EPS) errors.push('FIRST_START');
      const last = list[list.length - 1];
      if (finite(last.end) && Math.abs(last.end * scale - frames) > EPS) errors.push('FINAL_FRAME');
      return errors;
    };

    const solve = (list) => {
      const n = list.length;
      const starts = list.map((shot, i) => (finite(shot.start) ? shot.start * scale : (i * frames) / n));
      const ends = list.map((shot, i) => (finite(shot.end) ? shot.end * scale : ((i + 1) * frames) / n));
      const spans = list.map(spanFor);
      // Exact reachability bounds from cumulative min/max spans keep the search band tight.
      const head = [[0, 0]], tail = [[0, 0]];
      for (let i = 0; i < n; i++) head.push([head[i][0] + spans[i][0], head[i][1] + spans[i][1]]);
      for (let i = n - 1; i >= 0; i--) tail.unshift([tail[0][0] + spans[i][0], tail[0][1] + spans[i][1]]);
      const windows = head.map(([minHead, maxHead], k) => [
        Math.max(0, minHead, frames - tail[k][1]), Math.min(frames, maxHead, frames - tail[k][0])]);
      windows[0] = [0, 0];
      windows[n] = [frames, frames];
      const penalty = (i, value) => (i < n ? square(value - starts[i]) : 0) + (i ? square(value - ends[i - 1]) : 0);
      return frames > 0 ? closestTimes(windows, spans, penalty, 1) : null;
    };

    const apply = (shot, times, i) => ({ ...shot, start: toUnit(times[i]), end: toUnit(times[i + 1]) });
    const read = (shot) => [shot.start, shot.end];
    const hints = (list) => {
      const spans = list.map(spanFor);
      const minTotal = spans.reduce((sum, [lo]) => sum + lo, 0);
      const maxTotal = spans.reduce((sum, [, hi]) => sum + hi, 0);
      if (minTotal > frames) return [`MIN_DURATIONS_EXCEED_TOTAL need ${toUnit(minTotal)} have ${toUnit(frames)}`];
      if (maxTotal < frames) return [`MAX_DURATIONS_BELOW_TOTAL reach ${toUnit(maxTotal)} need ${toUnit(frames)}`];
      return [];
    };
    return { unit, fps, frames, total: toUnit(frames), validate, solve, apply, read, hints };
  }

  // Beat clock: each shot is a cut at atBeat. Cuts sit on the stride grid with bounded spacing.
  function beatConfig(plan, options) {
    const shots = plan.shots;
    const stride = Math.max(1, Math.round(positive(options.stride ?? plan.stride, 1)));
    const lastBeat = Math.max(0, ...shots.map((shot) => (finite(shot.atBeat) ? shot.atBeat : 0)));
    const totalBeats = Math.max(0, Math.floor(positive(options.totalBeats ?? plan.totalBeats, lastBeat)));
    const declared = options.spacing ?? plan.spacing;
    const spacing = Array.isArray(declared) && declared.length === 2 ? declared : [stride, Math.max(stride, totalBeats)];

    const validate = (list) => {
      const errors = [];
      list.forEach((shot, i) => {
        const n = i + 1;
        if (!finite(shot.atBeat)) { errors.push(`MISSING_TIME ${n}`); return; }
        if (!Number.isInteger(shot.atBeat) || shot.atBeat % stride !== 0) errors.push(`CUT_GRID ${n}`);
        if (shot.atBeat < 0 || shot.atBeat > totalBeats) errors.push(`OUT_OF_BOUNDS ${n}`);
        const prev = list[i - 1];
        if (prev && finite(prev.atBeat)) {
          const step = shot.atBeat - prev.atBeat;
          if (step < spacing[0] || step > spacing[1]) errors.push(`CUT_SPACING ${n} got ${step}`);
        }
      });
      if (finite(list[0].atBeat) && list[0].atBeat !== 0) errors.push('FIRST_BEAT');
      return errors;
    };

    const solve = (list) => {
      const targets = list.map((shot, i) => (finite(shot.atBeat) ? shot.atBeat : i * spacing[0]));
      const windows = list.map((_, i) => [i * spacing[0], Math.min(totalBeats, i * spacing[1])]);
      const penalty = (i, value) => square(value - targets[i]);
      return closestTimes(windows, list.slice(1).map(() => spacing), penalty, stride);
    };

    const apply = (shot, times, i) => ({ ...shot, atBeat: times[i] });
    const read = (shot) => [shot.atBeat];
    const hints = (list) => ((list.length - 1) * spacing[0] > totalBeats
      ? [`MIN_SPACING_EXCEEDS_TOTAL need ${(list.length - 1) * spacing[0]} have ${totalBeats}`]
      : []);
    return { unit: 'beat', stride, totalBeats, total: totalBeats, validate, solve, apply, read, hints };
  }

  function configFor(plan, options) {
    return isBeatPlan(plan, options) ? beatConfig(plan, options) : frameConfig(plan, options);
  }

  function schemaErrors(plan) {
    if (!isObject(plan) || !Array.isArray(plan.shots)) return ['SCHEMA plan.shots'];
    if (!plan.shots.length) return ['NO_SHOTS'];
    const bad = plan.shots.findIndex((shot) => !isObject(shot));
    return bad >= 0 ? [`SHOT_SCHEMA ${bad + 1}`] : [];
  }

  // Read-only check. Returns { clockUnit, errors }.
  function validateMotionTimeline(plan, options = {}) {
    const schema = schemaErrors(plan);
    if (schema.length) return { clockUnit: null, errors: schema };
    const cfg = configFor(plan, options);
    return { clockUnit: cfg.unit, total: cfg.total, errors: cfg.validate(plan.shots) };
  }

  // Deterministic repair of shot boundaries. Options:
  //   unit 'frame'|'second', clock 'beat', fps, duration (seconds), totalFrames,
  //   minShotSeconds / maxShotSeconds, minShotFrames / maxShotFrames,
  //   stride / spacing / totalBeats (beat clock), sortByStart (move whole shots by start time).
  // Returns { accepted, baselineAccepted, baselineErrors, plan, edits, creativePreserved, score, elapsedMs }.
  function repairMotionTimeline(plan, options = {}) {
    const started = clock();
    const finish = (result) => ({ ...result, elapsedMs: round6(clock() - started) });
    const schema = schemaErrors(plan);
    if (schema.length) {
      return finish({ accepted: false, baselineAccepted: false, baselineErrors: schema, errors: schema,
        plan, edits: [], creativePreserved: true, score: null, clockUnit: null });
    }
    const cfg = configFor(plan, options);
    const baselineErrors = cfg.validate(plan.shots);
    const evidence = { baselineAccepted: !baselineErrors.length, baselineErrors, clockUnit: cfg.unit, total: cfg.total };
    if (!baselineErrors.length) {
      return finish({ ...evidence, accepted: true, plan, edits: [], creativePreserved: true, score: 0 });
    }

    // Stable ordering moves whole shot records; titles, copy, camera and palette stay with their shot.
    const order = plan.shots.map((_, i) => i);
    if (options.sortByStart) {
      const key = (shot) => { const [first] = cfg.read(shot); return finite(first) ? first : Infinity; };
      order.sort((a, b) => key(plan.shots[a]) - key(plan.shots[b]) || a - b);
    }
    const shots = order.map((i) => plan.shots[i]);
    const fit = cfg.solve(shots);
    if (!fit) {
      return finish({ ...evidence, accepted: false, errors: ['NO_FEASIBLE_TIMELINE', ...cfg.hints(shots)],
        plan, edits: [], creativePreserved: true, score: null });
    }
    const repaired = { ...plan, shots: shots.map((shot, i) => cfg.apply(shot, fit.times, i)) };
    const errors = cfg.validate(repaired.shots);
    if (errors.length) {
      return finish({ ...evidence, accepted: false, errors, plan, edits: [], creativePreserved: true, score: null });
    }
    const edits = repaired.shots.flatMap((shot, i) => {
      const from = cfg.read(shots[i]), to = cfg.read(shot);
      const moved = order[i] !== i || from.some((t, j) => t !== to[j]);
      return moved ? [{ shot: i + 1, originalShot: order[i] + 1, id: shot.id ?? null, from, to }] : [];
    });
    const creativePreserved = assertCreativePreserved(plan, repaired, order);
    return finish({ ...evidence, accepted: true, plan: repaired, edits, creativePreserved, score: round6(fit.score) });
  }

  return Object.freeze({ SOLVER_VERSION, TIME_FIELDS, closestTimes, creativeFields, assertCreativePreserved, validateMotionTimeline, repairMotionTimeline });
});
