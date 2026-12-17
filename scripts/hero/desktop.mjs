// Wallpaper for the desktop. Draw the ridges on a four-pixel grid and
// repeat the same tree silhouette at different distances from the lake.
import { stitches } from './minnie.mjs';

const colors = {
  light: ['#eef0f1', '#ffffff', '#dee2e4', '#cdd3d6', '#b8c1c5', '#dfe4e6', '#889499', '#abb6ba', '#596468'],
  dark:  ['#191b1e', '#d4d8dd', '#25292e', '#30363b', '#41484e', '#252a30', '#14171a', '#343a40', '#101214'],
};

function ridge(points, bottom, fill) {
  let d = 'M0 ' + bottom;
  for (const [i, [x, y]] of points.entries()) {
    if (!i) continue;
    const [left, start] = points[i - 1];
    for (let px = left; px < x; px += 4) {
      const level = start + (y - start) * (px - left) / (x - left);
      d += 'V' + 4 * Math.round(level / 4) + 'h4';
    }
  }
  return `<path fill="${fill}" d="${d}V${bottom}Z"/>`;
}

const pine = [
  '.....#.....','.....#.....','....###....','....###....','...#####...',
  '....###....','...#####...','..#######..','...#####...','..#######..',
  '.#########.','..#######..','.#########.','###########','.....#.....','.....#.....',
];

export function landscape(mode) {
  const [sky, sun, far, middle, near, lake, tree, shore, grass] = colors[mode];
  const box = (x, y, w, h, c) => `<rect x="${x}" y="${y}" width="${w}" height="${h}" fill="${c}"/>`;
  let drawing = box(0, 0, 830, 500, sky);
  const disk = ['...#####...', '..#######..', '.#########.', '###########', '###########',
    '###########', '###########', '###########', '.#########.', '..#######..', '...#####...'];
  drawing += stitches(disk, 102, 94, 6, { '#': sun });
  if (mode === 'dark') {
    drawing += stitches(disk, 120, 82, 6, { '#': sky });
    for (const [x, y] of [[40, 98], [74, 164], [198, 92], [246, 134], [382, 106], [714, 84], [790, 150]]) {
      drawing += stitches(['.#.', '###', '.#.'], x, y, 2, { '#': near });
    }
  } else {
    for (const [x, y] of [[36, 128], [186, 150], [652, 94]]) {
      drawing += stitches(['.....###.....', '...#######...', '#############'], x, y, 4, { '#': sun });
    }
  }
  drawing += ridge([[0, 176], [52, 196], [100, 180], [156, 212], [238, 126], [318, 190],
    [436, 88], [546, 206], [720, 128], [830, 186]], 284, far);
  drawing += ridge([[0, 232], [84, 196], [132, 220], [182, 198], [228, 208], [374, 148],
    [516, 238], [584, 214], [774, 168], [830, 228]], 284, middle);
  drawing += ridge([[0, 216], [60, 242], [108, 262], [158, 248], [204, 234], [244, 226],
    [300, 240], [510, 274], [650, 210], [830, 190]], 284, near);
  drawing += box(0, 284, 830, 216, lake);
  for (const [x, y, w] of [[110, 290, 58], [128, 300, 46], [92, 308, 62], [116, 320, 80],
    [212, 306, 28], [244, 296, 88], [216, 352, 66], [676, 308, 154], [624, 320, 172]]) {
    drawing += box(x, y, w, 4, mode === 'dark' ? near : sun);
  }
  for (const [x, base, n] of [[98, 262, 1], [74, 252, 2], [216, 232, 2], [240, 228, 3],
    [8, 324, 8], [54, 308, 4], [728, 312, 6], [792, 330, 10]]) {
    drawing += stitches(pine, x - n * 5, base - n * 16, n, { '#': n <= 3 ? near : tree });
  }
  drawing += ridge([[0, 296], [88, 324], [152, 352], [266, 368], [444, 424], [830, 300]], 500, tree);
  drawing += ridge([[0, 354], [116, 372], [228, 380], [396, 448], [830, 354]], 500, shore);
  drawing += ridge([[0, 450], [152, 472], [230, 452], [390, 464], [670, 406], [830, 424]], 500, grass);
  for (const [x, y] of [[18, 438], [62, 454], [204, 460], [242, 444], [550, 424], [788, 416]]) {
    drawing += stitches(['..#..', '#.#.#', '.###.'], x, y, 4, { '#': grass });
  }
  return '<g shape-rendering="crispEdges">' + drawing + '</g>';
}
