// Replay an asciicast through @xterm/headless, paint each frame as HTML,
// screenshot it with Playwright, and join the frames into a GIF with ffmpeg.
// usage: node render.js IN.cast OUT.gif [fps] [--still=SECONDS:OUT.png ...]
// DSF sets the device scale factor (default 2, for sharp text on HiDPI screens).
const fs = require('fs'), path = require('path'), { execFileSync } = require('child_process');
const { chromium } = require('playwright');
const { Terminal } = require('@xterm/headless');
const [inp, out, fpsArg, ...rest] = process.argv.slice(2);
const fps = Number(fpsArg || 10);
const stills = rest.filter(a => a.startsWith('--still=')).map(a => a.slice(8).split(':'));
const lines = fs.readFileSync(inp, 'utf8').trim().split('\n');
const head = JSON.parse(lines[0]); const events = lines.slice(1).map(l => JSON.parse(l));
const dur = events.length ? events[events.length - 1][0] + 1.0 : 1;
const BG = '#14161b', FG = '#e0e2ea';
const pal = ['#07080d','#ffc0b9','#b3f6c0','#fce094','#a6dbff','#ffcaff','#8cf8f7','#eef1f8',
  '#4f5258','#ffc0b9','#b3f6c0','#fce094','#a6dbff','#ffcaff','#8cf8f7','#eef1f8'];
const c256 = n => { if (n < 16) return pal[n]; if (n >= 232) { const v = 8 + (n - 232) * 10; return `rgb(${v},${v},${v})`; }
  n -= 16; const s = [0, 95, 135, 175, 215, 255]; return `rgb(${s[Math.floor(n / 36)]},${s[Math.floor(n / 6) % 6]},${s[n % 6]})`; };
const rgb = v => '#' + v.toString(16).padStart(6, '0');
const color = (cell, fg) => {
  const rgbMode = fg ? cell.isFgRGB() : cell.isBgRGB(), palMode = fg ? cell.isFgPalette() : cell.isBgPalette();
  const v = fg ? cell.getFgColor() : cell.getBgColor();
  return rgbMode ? rgb(v) : palMode ? c256(v) : null;
};
const esc = s => s.replace(/&/g, '&amp;').replace(/</g, '&lt;');
function frameHtml(term) {
  const buf = term.buffer.active; const rows = [];
  const cur = { x: buf.cursorX, y: buf.cursorY };
  const cursorOn = !term._core.coreService.isCursorHidden;
  for (let y = 0; y < term.rows; y++) {
    const line = buf.getLine(buf.viewportY + y); let html = '';
    for (let x = 0; x < term.cols; x++) {
      const c = line.getCell(x); if (!c || c.getWidth() === 0) continue;
      let fg = color(c, true) || FG, bg = color(c, false);
      if (c.isInverse()) { const f = fg; fg = bg || BG; bg = f; }
      if (cursorOn && x === cur.x && y === cur.y) { const f = fg; fg = bg || BG; bg = f; }
      const st = [`color:${fg}`]; if (bg) st.push(`background:${bg}`);
      if (c.isBold()) st.push('font-weight:700'); if (c.isItalic()) st.push('font-style:italic');
      if (c.isDim()) st.push('opacity:.6'); if (c.isUnderline()) st.push('text-decoration:underline');
      const w = c.getWidth();
      html += `<span style="${st.join(';')};width:${w}ch">${esc(c.getChars() || ' ')}</span>`;
    }
    rows.push(`<div class=r>${html}</div>`);
  }
  return rows.join('');
}
(async () => {
  const term = new Terminal({ cols: head.width, rows: head.height, allowProposedApi: true });
  const browser = await chromium.launch();
  const page = await browser.newPage({ deviceScaleFactor: Number(process.env.DSF || 2) });
  await page.setContent(`<html><head><style>
    body{margin:0;background:${BG}} #t{padding:12px 14px;display:inline-block;background:${BG};
    font:15px/1.3 'JetBrains Mono','DejaVu Sans Mono',monospace;color:${FG}}
    .r{height:1.3em;white-space:pre;display:flex} .r span{display:inline-block;overflow:visible;text-align:left}
    </style></head><body><div id="t"></div></body></html>`);
  await page.evaluate(() => document.fonts.ready);
  const el = await page.$('#t');
  const dir = fs.mkdtempSync(path.join(path.dirname(path.resolve(out)), '.frames-'));
  let i = 0, n = 0, last = null;
  for (let k = 0; k * (1 / fps) <= dur; k++) {
    const t = k / fps; let chunk = '';
    while (i < events.length && events[i][0] <= t) chunk += events[i++][2];
    if (chunk) await new Promise(r => term.write(chunk, r));
    const html = frameHtml(term);
    if (html !== last) { await page.evaluate(h => { document.getElementById('t').innerHTML = h; }, html); last = html; }
    const f = path.join(dir, `f${String(n++).padStart(5, '0')}.png`);
    await el.screenshot({ path: f });
    for (const [sec, png] of stills) if (Math.abs(t - Number(sec)) < 0.5 / fps) fs.copyFileSync(f, png);
  }
  await browser.close();
  execFileSync('ffmpeg', ['-y', '-loglevel', 'error', '-framerate', String(fps), '-i', path.join(dir, 'f%05d.png'),
    '-vf', 'split[a][b];[a]palettegen=max_colors=96:stats_mode=diff[p];[b][p]paletteuse=dither=none:diff_mode=rectangle',
    '-loop', '0', out]);
  fs.rmSync(dir, { recursive: true });
})();
