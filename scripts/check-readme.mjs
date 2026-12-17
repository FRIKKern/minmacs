// Offline. Use Node and Python's standard library, as on the Ubuntu plan job.
// Regenerate the illustrations with node scripts/generate-hero.mjs.
import { execFileSync } from 'node:child_process';
import { readFileSync, realpathSync } from 'node:fs';
import { resolve, sep } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = realpathSync(fileURLToPath(new URL('../', import.meta.url)));
const run = (command, args) => execFileSync(command, args, { cwd: root, stdio: 'inherit' });
const readme = readFileSync(resolve(root, 'README.md'), 'utf8');
const errors = [], files = new Set(), svgs = new Set();

function destination(target) {
  if (!target) return errors.push('Empty link or image path');
  if (/^https?:\/\//i.test(target) || /^mailto:/i.test(target)) return;
  try {
    const [url, fragment] = target.split('#');
    const path = decodeURIComponent(url.split('?')[0]) || 'README.md';
    const file = realpathSync(resolve(root, path));
    if (file !== root && !file.startsWith(root + sep)) throw Error('outside the checkout');
    files.add(file);
    if (/\.svg$/i.test(file)) svgs.add(file);
    if (fragment && /\.md$/i.test(file)) {
      const markdown = readFileSync(file, 'utf8');
      const headings = [...markdown.matchAll(/^#{1,6}\s+(.+)$/gm)].map(([, heading]) =>
        heading.toLowerCase().replace(/[^\p{L}\p{N}_ -]/gu, '').replaceAll(' ', '-'));
      if (!headings.includes(decodeURIComponent(fragment))) throw Error('missing heading');
    }
  } catch (e) {
    errors.push(`${target} (${e.message})`);
  }
}

function attr(tag, key) {
  const match = tag.match(new RegExp(`\\s${key}\\s*=\\s*(?:"([^"]*)"|'([^']*)'|([^\\s>]+))`, 'i'));
  return (match?.[1] ?? match?.[2] ?? match?.[3] ?? '').trim();
}

function links() {
  // Inline links, images (including linked images), and reference definitions.
  const body = readme.replace(/^```[^\n]*\n[\s\S]*?^```\s*$/gm, '').replace(/`[^`\n]+`/g, '');
  for (const [, angled, plain] of body.matchAll(/(?:\]\(\s*|^ {0,3}\[[^\]\n]+\]:\s*)(?:<([^>]+)>|((?:[^\s()]|\([^()]*\))*))/gm)) {
    destination(angled ?? plain);
  }
  for (const [tag] of body.matchAll(/<[a-z][^>]*>/gi)) {
    for (const key of ['href', 'src', 'srcset']) {
      if (!new RegExp('\\s' + key + '\\s*=', 'i').test(tag)) continue;
      const value = attr(tag, key);
      if (key === 'srcset') {
        for (const candidate of value.split(',')) destination(candidate.trim().split(/\s+/)[0]);
      } else destination(value);
    }
  }
  const pictures = [...body.matchAll(/<picture\b[^>]*>([\s\S]*?)<\/picture>/gi)];
  if (pictures.length !== (body.match(/<picture\b/gi) ?? []).length) errors.push('Unclosed picture');
  for (const [, picture] of pictures) {
    const img = picture.match(/<img\b[^>]*>/i)?.[0] || '';
    const sources = picture.match(/<source\b[^>]*>/gi) ?? [];
    const variant = mode => attr(sources.find(tag =>
      attr(tag, 'media').replaceAll(/\s/g, '') === '(prefers-color-scheme:' + mode + ')') || '', 'srcset');
    const dark = variant('dark'), light = variant('light');
    if (!dark || !light || dark === light || !attr(img, 'alt') || !attr(img, 'src')) {
      errors.push('Picture needs distinct dark and light sources, a fallback and alt text: ' + img);
    }
  }
  for (const hero of ['brand/hero-dark.svg', 'brand/hero-light.svg', 'hero.svg']) {
    if (!svgs.has(resolve(root, 'docs/images', hero))) errors.push('Missing hero link: ' + hero);
  }
}

try {
  run(process.execPath, ['scripts/generate-hero.mjs', '--check']);
  const banned = /\b(?:TBD|TODO|FIXME|Claude|GPT\d*|Gemini|Astra|Opus|Fable|Neon|Codex|Sonnet|Haiku)\b|\/Users\//i;
  readme.split('\n').forEach((line, i) => {
    const match = line.match(banned);
    if (match) errors.push(`README.md:${i + 1} contains ${match[0]}`);
  });
  links();
  if (errors.length) throw Error(errors.join('\n'));
  run('python3', ['-I', 'scripts/check-svg.py', ...svgs]);
  console.log(`README checked · ${files.size} local paths · ${svgs.size} SVGs · generated art current`);
} catch (e) {
  console.error(e.message);
  process.exitCode = 1;
}
