// Run with Node, with --check in CI. No browser or build dependencies.
// The example uses tenths of a GB so the gauge, menu, receipts and totals
// always agree. The active editor and worktree never enter the reclaim sum.
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { landscape } from './hero/desktop.mjs';
import { face, puppy, stitches } from './hero/minnie.mjs';

const root = fileURLToPath(new URL('../', import.meta.url));
const ink = 'var(--ink)', paper = 'var(--paper)', muted = 'var(--muted)';
const edge = 'var(--edge)', soft = 'var(--soft)', line = 'var(--line)';
const ok = 'var(--ok)', amber = 'var(--amber)';
const palette = {
  light: '--ink:#141414;--paper:#fff;--soft:#f7f7f7;--bar:#efefef;--edge:#c1c1c1;--line:#d4d4d4;--muted:#555;--ok:#187340;--amber:#985800;--hot:#d29922;--pressed:#393939',
  dark: '--ink:#ededed;--paper:#1f1f1f;--soft:#181818;--bar:#2c2c2c;--edge:#444444;--line:#444;--muted:#bebebe;--ok:#3fcf8e;--amber:#f5bf54;--hot:#d29922;--pressed:#bababa',
};
function theme(mode) {
  const vars = (which) => 'svg{' + palette[which] + '}';
  return mode === 'auto'
    ? vars('light') + '@media(prefers-color-scheme:dark){' + vars('dark') + '.day{display:none}.night{display:inline}}'
    : vars(mode);
}

function font(name, file) {
  const data = readFileSync(join(root, 'scripts/hero', file + '-var-latin.woff2')).toString('base64');
  return `@font-face{font-family:"${name}";font-weight:100 900;src:url(data:font/woff2;base64,${data}) format("woff2")}`;
}
const fonts = font('Geist', 'Geist') + '\n' + font('Geist Mono', 'GeistMono');
const text = (x, y, value, cls = '', color = ink, align = 'start') =>
  `<text x="${x}" y="${y}" class="${cls}" fill="${color}" text-anchor="${align}">${value}</text>`;
const box = (x, y, w, h, color, r = 0) =>
  `<rect x="${x}" y="${y}" width="${w}" height="${h}" rx="${r}" fill="${color}"/>`;
const draw = (d, color, w = 2) =>
  `<path d="${d}" fill="none" stroke="${color}" stroke-width="${w}" stroke-linejoin="round" stroke-linecap="round"/>`;
const at = (x, y, content) => `<g transform="translate(${x} ${y})">${content}</g>`;
const group = (name, content) => `<g class="${name}">${content}</g>`;
const pixel = (x, y, rows, color = ink, n = 2) => stitches(rows, x, y, n, { '#': color });
const check = ['.......##', '......###', '.....###.', '##..###..', '######...', '.####....', '..##.....'];

// Two-pixel stair steps. An inset second fill leaves a one-pixel seam.
function knit(x, y, w, h, color, border) {
  const shape = (x, y, w, h, fill) =>
    `<path fill="${fill}" d="M${x + 6} ${y}h${w - 12}v2h4v4h2v${h - 12}h-2v4h-4v2h-${w - 12}v-2h-4v-4h-2v-${h - 12}h2v-4h4Z"/>`;
  return border ? shape(x, y, w, h, border) + shape(x + 1, y + 1, w - 2, h - 2, color) : shape(x, y, w, h, color);
}

const length = 18, open = 3.16, press = 6.24, start = press + .16;
const nodeDone = 8.8, browserDone = 11.2, finish = 13.6;
const still = finish + 2.2, close = finish + 3.2;
const glide = 'cubic-bezier(.2,.8,.2,1)';
const css = [];
// Every track has a real resting style drawn from the same finished frame.
// Only explicitly marked moves interpolate. All other changes share a clock
// and switch at the same instant, including the two sides of a text change.
function track(name, property, frames) {
  const base = frames.filter(([sec]) => sec <= still).at(-1)[1];
  const keys = frames.map(([sec, value, ease]) => {
    if (sec < 0 || sec > length) throw new Error(name + ': frame outside the loop');
    return `${+(sec * 100 / length).toFixed(4)}%{${property}:${value}${ease ? ';animation-timing-function:' + ease : ''}}`;
  });
  css.push(`.${name}{${property}:${base};animation:${name} ${length}s steps(1,end) infinite}@keyframes ${name}{${keys.join('')}}`);
  return name;
}

// Emit each pose only once, including poses that recur during the loop.
function swap(name, frames, render) {
  return [...new Set(frames.map(([, state]) => state))].map((state, i) => {
    if (state === null) return '';
    const keys = frames.map(([sec, s]) => [sec, Number(s === state)])
      .filter(([, value], j, all) => !j || value !== all[j - 1][1]);
    return group(track(name + i, 'opacity', keys), render(state));
  }).join('');
}
const show = (name, a, b, svg) => group(track(name, 'opacity', [[0, 0], [a, 1], [b, 0]]), svg);
const move = (x, y) => `translate(${x}px,${y}px)`;
const poses = [
  [0, 'sleep'], [0.64, 'breath'], [1.32, 'sleep'], [1.72, 'drowsy'], [1.94, 'peek'], [2.1, 'awake'],
  [5.54, 'blink'], [5.68, 'awake'], [10.14, 'blink'], [10.28, 'awake'],
  [finish, 'perk'], [finish + .44, 'awake'], [finish + .86, 'peek'],
  [finish + 1.08, 'drowsy'], [finish + 1.36, 'sleep'], [16.1, 'breath'], [17, 'sleep'],
];
const expression = (pose) => pose === 'breath' ? 'sleep' : pose === 'blink' ? 'awake' : pose;
function minnie() {
  const z = pixel(222, 250, ['#####', '...##', '..##.', '.##..', '#####'], ink, 4);
  const drift = track('drift', 'transform', [
    [0, move(0, 0)], [0.48, move(4, -6)], [0.96, move(8, -12)], [1.4, move(12, -18)],
    [15.2, move(-8, 12)], [15.6, move(-4, 6)], [16, move(0, 0)], [16.4, move(4, -6)],
    [16.8, move(8, -12)], [17.2, move(12, -18)], [17.8, move(0, 0)],
  ]);
  return box(34, 398, 212, 16, '#14141444', 8)
    + swap('pug', poses, pose => puppy(expression(pose), pose === 'breath', pose === 'blink'))
    + swap('snore', [[0, 1], [1.64, null], [15.2, 1], [17.6, null], [17.8, 1]], () => group(drift, z));
}

const processes = [
  // name, footprint, reason, action, receipt, time of receipt
  ['node', 41, 'Idle · agent exited', 'Stopping', 'Stopped', nodeDone],
  ['Chromium', 21, 'Idle browser', 'Quitting', 'Quit', browserDone],
  ['Simulator', 6, 'Idle device', 'Quitting', 'Quit', finish],
  ['Xcode', 18, 'Used by agent'],
];
const initial = 142, capacity = 160;
const total = processes.reduce((sum, [, size, , , , end]) => sum + (end ? size : 0), 0);
const used = [[0, initial - total], [0.66, 86], [1.02, 104], [1.4, 119], [1.72, 134], [2.1, initial]];
// Count each receipt in whole tenths, with a longer hold on the last stitches.
for (const [, size, , , , end] of processes) {
  if (!end) continue;
  const before = used.at(-1)[1];
  for (const [offset, share] of [[-.48, .25], [-.4, .5], [-.3, .72], [-.17, .9], [0, 1]]) {
    const next = before - Math.round(size * share);
    if (next !== used.at(-1)[1]) used.push([end + offset, next]);
  }
}
const amount = n => (n / 10).toFixed(1) + ' GB';

function menuBar() {
  const selected = show('selected', open - .14, close + .2, box(488, 2, 152, 42, 'var(--line)', 8));
  const apple = `<path fill="${ink}" d="M27 17c-6-4-13 1-11 9 1 5 5 10 8 8 2-1 3-1 6 0 3 1 6-3 7-7-5-2-6-8-1-10-3-3-6-2-9 0m-1-2c4 0 6-3 6-6-3 0-6 3-6 6"/>`;
  const menus = [[54, 'Terminal'], [144, 'Shell'], [204, 'Edit'], [256, 'View'], [316, 'Window'], [404, 'Help']];
  const wifi = draw('M662 19q10-10 20 0 M665 23q7-7 14 0 M669 27q3-3 6 0', ink, 3) + box(671, 29, 2, 2, ink);
  const battery = box(699, 16, 26, 14, ink, 4) + box(701, 18, 22, 10, soft, 2)
    + box(703, 20, 14, 6, ink, 1) + box(727, 20, 2, 6, ink, 1);
  return box(0, 0, 830, 46, soft) + box(0, 45, 830, 1, edge) + apple
    + menus.map(([x, value], i) => text(x, 29, value, i ? 'label' : 'title')).join('')
    + selected + swap('icon', poses.map(([t, p]) => [t, expression(p)]), pose => face(pose, 496, 4, 2))
    + swap('reading', used, n => text(628, 29, amount(n), 'mono title', n > 128 ? amber : ink, 'end'))
    + wifi + battery + text(808, 29, '9:41', 'title mono', ink, 'end');
}

function terminal() {
  return knit(330, 158, 406, 216, '#0002') + knit(326, 152, 406, 216, paper, edge)
    + knit(327, 153, 404, 38, 'var(--bar)') + box(327, 180, 404, 12, 'var(--bar)')
    + [344, 364, 384].map(x => box(x, 166, 12, 12, muted, 6)).join('')
    + text(529, 178, 'minmacs · zsh', 'label', ink, 'middle')
    + text(350, 224, '% git status -sb', 'mono title')
    + text(350, 252, '## fix-search', 'mono title', muted)
    + text(360, 280, 'M Sources/CLI/MMArgs.m', 'mono title', muted)
    + text(350, 320, '% ./test.sh ask', 'mono title')
    + text(350, 348, '== core', 'mono title', muted);
}

function processIcon(i, y) {
  const paths = [
    draw('M5 7l4 4-4 4M12 16h6', paper),
    draw('M3 12h18M12 3c-6 3-6 15 0 18 6-3 6-15 0-18Z', paper),
    box(5, 5, 14, 11, paper, 1) + box(8, 18, 8, 2, paper, 1),
    draw('M5 18l9-11m-4-1 7 6 2-3-7-6M5 7l10 12', paper),
  ];
  return at(294, y - 18, box(0, 0, 24, 24, muted, i === 1 ? 12 : 6) + paths[i]);
}

function row([name, size, reason, action, receipt, end], i) {
  const y = 206 + i * 40;
  let status = text(490, y, reason, 'label', muted);
  if (end) {
    const begin = i ? processes[i - 1][5] : start;
    const arc = draw('M0-7A7 7 0 0 1 7 0', amber, 3);
    status = swap('status' + i, [[0, reason], [begin, action], [end, receipt]], value => {
      if (value === receipt) return pixel(490, y - 13, check, ok) + text(518, y, receipt, 'label', ok);
      if (value === action) return at(498, y - 6, group('turn', arc)) + text(518, y, action, 'label', amber);
      return text(490, y, value, 'label', muted);
    });
  }
  return processIcon(i, y) + text(332, y, name, 'title') + status
    + text(778, y, amount(size), 'mono title', ink, 'end');
}

function gauge() {
  const dial = draw('M296 104a16 16 0 1 1 30 0', muted, 4)
    + swap('needle', [[0, 'M311 99l10-12'], [nodeDone, 'M311 99l2-14'], [browserDone, 'M311 99l-5-13'], [finish, 'M311 99l-9-9']],
      d => draw(d, '#e5577a', 4)) + box(307, 95, 8, 8, ink, 4);
  const slots = fill => Array.from({ length: 54 }, (_, i) => box(294 + i * 9, 120, 7, 12, fill)).join('');
  const readings = used.filter(([time]) => time >= 2.1);
  readings[0] = [0, initial];
  const progress = track('meter', 'transform', readings.map(([time, value]) =>
    [time, move(-9 * (54 - Math.round(54 * value / capacity)), 0)]));
  const heat = track('heat', 'fill', [[0, 'var(--hot)'], [nodeDone, ok]]);
  return dial + text(340, 102, 'MinMacs', 'major')
    + text(590, 102, 'Memory', 'label', muted, 'end')
    + swap('amount', readings, n => text(778, 103, (n / 10).toFixed(1) + ' / 16 GB', 'mono title', ink, 'end'))
    + slots(line) + `<g clip-path="url(#track)">` + group(progress, group(heat, slots('inherit'))) + '</g>';
}

function dock() {
  const button = (label, fill, color) =>
    box(604, 416, 174, 42, fill, 21) + text(691, 443, label, 'title', color, 'middle');
  const before = box(294, 431, 12, 12, 'var(--hot)', 6) + text(318, 443, 'High memory pressure', 'title', amber);
  const final = pixel(294, 430, check, ok) + text(324, 443, amount(total) + ' reclaimed', 'major', ink);
  const steps = [[0, 'review'], [start, 0], ...used.filter(([t]) => t > start).map(([t, n]) => [t, initial - n])];
  return box(269, 400, 534, 1, line)
    + swap('result', steps, n => {
      if (n === 'review') return before;
      if (n === total) return final;
      return text(294, 443, amount(n) + ' reclaimed', 'major');
    })
    + swap('button', [[0, 'ready'], [press, 'pressed'], [start, 'busy'], [finish, 'done']], state => {
      if (state === 'done') return button('Restore', ink, paper);
      if (state === 'busy') return button('Reclaiming', 'var(--bar)', muted);
      const label = 'Fix Everything';
      return state === 'pressed' ? at(0, 2, button(label, 'var(--pressed)', paper)) : button(label, ink, paper);
    });
}

function panel() {
  const reveal = track('panel', 'clip-path', [
    [0, 'inset(0 0 100% 0)'], [open, 'inset(0 0 100% 0)', glide], [open + .28, 'inset(0)'],
    [close, 'inset(0)', glide], [close + .22, 'inset(0 0 100% 0)'],
  ]);
  const entrance = track('slide', 'transform', [
    [0, move(0, -8)], [open, move(0, -8), glide], [open + .22, move(0, 0)],
    [close, move(0, 0), glide], [close + .22, move(0, -8)],
  ]);
  const shadow = knit(274, 74, 536, 412, '#0002') + knit(270, 68, 536, 412, '#0002');
  const arrow = '<path fill="var(--edge)" d="M504 66l14-14 14 14Z"/><path fill="var(--paper)" d="M505 66l13-12 13 12Z"/>';
  const headers = text(294, 168, 'Process', 'label', muted) + text(490, 168, 'Status', 'label', muted)
    + swap('when', [[0, 'Memory'], [start, 'Before']], v => text(778, 168, v, 'label', muted, 'end'))
    + box(294, 178, 484, 1, line);
  const lock = draw('M3 10V7a6 6 0 1 1 12 0v3', ok, 3) + box(0, 9, 18, 14, ok, 3) + box(8, 13, 2, 6, soft);
  const worktree = knit(288, 344, 496, 44, soft)
    + at(298, 354, lock) + text(332, 372, 'fix-search', 'mono title')
    + text(490, 372, 'Active worktree', 'label', muted) + text(770, 372, 'Protected', 'title', ok, 'end');
  return group(reveal, group(entrance, shadow + knit(268, 64, 536, 412, paper, edge) + arrow
    + gauge() + headers + processes.map(row).join('') + worktree + dock()));
}

function pointer() {
  const cursor = '<path d="M1 1v24l6-6 5 11 5-2-5-11h9Z" fill="#141414" stroke="white" stroke-width="2" stroke-linejoin="round"/>';
  return group(track('pointer', 'transform', [
    [0, move(846, 286)], [2.24, move(846, 286), glide], [2.92, move(524, 28)],
    [4.58, move(524, 28), glide], [5.36, move(750, 444)],
    [press, move(750, 444), glide], [start, move(750, 446)],
    [start + .16, move(750, 446), glide], [start + .54, move(846, 484)],
    [close - .8, move(846, 116), glide], [close - .16, move(524, 28)],
    [close + .26, move(524, 28), glide], [close + .92, move(846, 286)],
  ]), cursor);
}

const body = terminal() + minnie() + menuBar() + panel() + pointer();
function hero(mode) {
  const backdrop = mode === 'auto'
    ? group('day', landscape('light')) + group('night', landscape('dark')) : landscape(mode);
  return `<svg xmlns="http://www.w3.org/2000/svg" width="830" height="500" viewBox="0 0 830 500" role="img" aria-labelledby="title desc">
<title id="title">MinMacs frees ${amount(total)} while an agent keeps working</title>
<desc id="desc">Minnie wakes as memory use climbs to ${amount(initial)}. Fix Everything stops an idle node server after its agent exits and quits Chromium and Simulator. Xcode and the active fix-search worktree stay protected. Memory settles at ${amount(initial - total)}. Restore is ready and Minnie perks up, then falls asleep.</desc>
<!-- Generated by scripts/generate-hero.mjs. Geist and Geist Mono, SIL OFL 1.1, scripts/hero/Geist-OFL.txt. -->
<style>
${fonts}
.night{display:none}
${theme(mode)}
text{font:500 15px Geist,system-ui,sans-serif}
.label{font-size:15px}.title,.major{font-size:16px;font-weight:600}
.mono{font-family:"Geist Mono",monospace;font-weight:500}
.turn{animation:turn .6s steps(4,end) infinite}@keyframes turn{to{transform:rotate(360deg)}}
${css.join('\n')}
@media (prefers-reduced-motion: reduce){*{animation:none!important}}
</style>
<defs>
<clipPath id="track"><rect x="294" y="120" width="484" height="12"/></clipPath>
<clipPath id="screen"><rect width="830" height="500" rx="12"/></clipPath>
</defs>
<g clip-path="url(#screen)">
${backdrop}
${body}
</g>
</svg>
`;
}

function milestones(mode) {
  const stops = [[120, '1.2 released'], [410, 'Five experts in 2.0'], [710, 'Release and polish']];
  const dots = stops.map(([x, label], i) =>
    (i < 2 ? pixel(x - 10, 16, check, ok) : '')
    + text(x, 66, label, '', ink, 'middle')).join('');
  return `<svg xmlns="http://www.w3.org/2000/svg" width="830" height="80" viewBox="0 0 830 80" role="img" aria-labelledby="title desc">
<title id="title">MinMacs milestones</title>
<desc id="desc">1.2 is available. The 2.0 preview has all five experts. Release and performance work are in progress.</desc>
<style>
${theme(mode)}
text{font:600 17px system-ui,sans-serif}
.wake{opacity:0;animation:wake 6s steps(1,end) infinite}.rest{animation:rest 6s steps(1,end) infinite}
@keyframes wake{0%,52%,100%{opacity:0}12%,48%{opacity:1}}
@keyframes rest{0%,52%,100%{opacity:1}12%,48%{opacity:0}}
@media (prefers-reduced-motion: reduce){*{animation:none!important}}
</style>
<path d="M434 23H686" stroke="var(--edge)" stroke-width="2" stroke-dasharray="4 8"/>
${box(144, 22, 242, 2, muted) + dots}
${group('rest', face('sleep', 688, 6, 2)) + group('wake', face('awake', 688, 6, 2))}
</svg>
`;
}

const files = {
  'docs/images/brand/hero-light.svg': hero('light'),
  'docs/images/brand/hero-dark.svg': hero('dark'),
  'docs/images/hero.svg': hero('auto'),
  'docs/brand/milestones-light.svg': milestones('light'),
  'docs/brand/milestones-dark.svg': milestones('dark'),
};
const checking = process.argv.includes('--check');
for (const [file, svg] of Object.entries(files)) {
  const path = join(root, file);
  if (checking) {
    if (readFileSync(path, 'utf8') !== svg) {
      console.error(file + ' is stale. Run node scripts/generate-hero.mjs');
      process.exitCode = 1;
    }
  } else {
    mkdirSync(dirname(path), { recursive: true });
    writeFileSync(path, svg);
    console.log(file);
  }
}
