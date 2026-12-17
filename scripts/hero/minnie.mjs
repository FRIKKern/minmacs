// Minnie is drawn in whole stitches. The menu icon and the dog on the shore
// share a face, including the two frames between eyes shut and eyes open.
const wool = {
  '#': '#261f20', e: '#4b3934', m: '#634a40', t: '#b8865e', a: '#e3b880',
  f: '#f6d49e', c: '#ffe8be', w: '#ffffff', r: '#e5577a',
};

export function stitches(rows, x, y, size, palette = { '#': 'var(--ink)' }) {
  const paths = {};
  rows.forEach((row, j) => {
    for (const run of row.matchAll(/([^.])\1*/g)) {
      const color = palette[run[1]];
      if (!color) throw new Error('Unknown stitch ' + run[1]);
      const width = size * run[0].length;
      paths[color] = (paths[color] || '') +
        `M${x + size * run.index} ${y + size * j}h${width}v${size}h-${width}z`;
    }
  });
  return '<g shape-rendering="crispEdges">' + Object.entries(paths)
    .map(([color, d]) => `<path fill="${color}" d="${d}"/>`).join('') + '</g>';
}

const head = [
  '......##########......',
  '...###affffffffa###...',
  '..#ee#fffaaffffafee#..',
  '.#emm#fattaaattaf#me#.',
  '#emm#afaaffffaafa#mme#',
  '#emm#ffftfffftfff#mme#',
  '#ee#fattatfftattaf#ee#',
  '#ee#aaaaaffffaaaaa#ee#',
  '.##taaaaaffffaaaaat##.',
  '..#aaaaaaattaaaaaaa#..',
  '..#aaaaat####taaaaa#..',
  '..#taaat#ew###taaat#..',
  '...#aat#ee##ee#taa#...',
  '...#tat#e####e#tat#...',
  '....#ta##emme##at#....',
  '.....#ta######at#.....',
  '......##tttttt##......',
  '........######........',
];

// For the last checkmark, the tips of both ears pop above her head.
const earsUp = [
  '.#ee##############ee#.',
  '#eemm#affffffffa#mmee#',
  '#eemm#fffaaffffaf#mee#',
  '#emm#tfattaaattaft#me#',
  '#ee#tafaaffffaafat#ee#',
  '.##taffftfffftfffat##.',
  '..#tfattatfftattaft#..',
  '..#aaaaaaffffaaaaaa#..',
  '..#taaaaaffffaaaaat#..',
  ...head.slice(9),
];

const eyes = {
  awake: ['.###.', '##w##', '#####', '.###.'],
  perk:  ['.....', '.###.', '##.##', '#...#'],
  peek:  ['.....', '.###.', '#####', '.###.'],
  drowsy:['.....', '.....', '#####', '.###.'],
  sleep: ['.....', '.....', '#...#', '.###.'],
};

export function face(pose, x, y, size) {
  const rows = (pose === 'perk' ? earsUp : head).map((row, j) => {
    if (j < 7 || j > 10) return row;
    const eye = eyes[pose][j - 7];
    const overlay = '....' + eye + '....' + eye + '....';
    return [...row].map((cell, i) => overlay[i] === '.' ? cell : overlay[i]).join('');
  });
  if (pose === 'awake') {
    rows[1] = '...###affffffffa####..';
    rows[2] = '..#ee#fffaaffffafeme#.';
    rows[14] = '....#ta##erre##at#....';
  } else if (pose === 'perk') {
    rows[14] = '....#ta##erre##at#....';
    rows[15] = '.....#ta##rr##at#.....';
    rows.unshift('.###..............###.');
    y -= size;
  }
  return stitches(rows, x, y, size, wool);
}

// Her paws stay planted. The back rises one row on an in-breath.
// The curl follows the head a beat late as she settles.
const body = [
  '.....................###########....',
  '...................##afffffffffa#...',
  '.................##affffffffffffa#..',
  '....####.......##afffffffffffffffa#.',
  '..##aaaa#....##afffffffffffffffffa#.',
  '.#af###fa####afffffffffffffffffffa#.',
  '#af#...#afffffffffffffffffaaaaaaaat#',
  '#af#.##at#fffffffffffffaaaaaaatttat#',
  '#af##aat#ffffffffffffaaaaaatttaaaat#',
  '.#aaaa##afffffffffaaaaaatttaaaffaat#',
  '..####tafffffaaaaaaattttaafffffffat#',
  '.....#afffaaaaaaattt#aaaaafffffffat#',
  '....#affaaaaatttt###aaaffffffffffat#',
  '....#afaaaaat#aaaataafffffffffffaat#',
  '...#aafaaatt#aaaaatfffaaffffffaaat#.',
  '...#aaaaaat#aaaattfffaaffffffaaatt#.',
  '...#taaaaaat####tfffffaffffaaaatt#..',
  '....#ttaaaaaaaattffaffaffaaaaatt#...',
  '.....##ttttttttttttttttttttttt##....',
  '.......#######################......',
];
const paw = ['..####..', '.#cccc#.', '#ffafff#', '#atataa#', '.######.'];
const tailUp = [
  '...####...', '.##afff##.', '#af####fa#', '#af#...#a#',
  '#af#.##aa#', '#af##aat#f', '.#aaaa##af', '..####taff',
  '.....#afff', '.....#afff', '.....#taff',
];

export function puppy(pose, breath = false, blink = false) {
  const lift = { sleep: 0, drowsy: 2, peek: 5, awake: 7, perk: 8 }[pose];
  const back = body.slice();
  if (breath) back.splice(7, 0, back[6]);
  if (pose === 'perk') {
    tailUp.forEach((row, j) => { back[j] = row + back[j].slice(row.length); });
  } else if (pose === 'awake') {
    back[3] = '.....##........##afffffffffffffffa#.';
    back[4] = '...##aa##....##afffffffffffffffffa#.';
  }
  let out = stitches(back, 16, 290 - (breath ? 6 : 0), 6, wool);
  if (lift) {
    out += stitches(['##rrrrrrrrrrrrr#', '.##rrrrrrrrrr##.', '...##########...'], 130, 374 - lift * 6, 6, wool);
  }
  return out + stitches(paw, 112, 386, 6, wool) + stitches(paw, 190, 386, 6, wool)
    + face(blink ? 'sleep' : pose, 106, 286 - lift * 6, 6);
}
