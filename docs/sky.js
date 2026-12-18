// O céu de pontos do Dot na web. A conta é a de Sources/Dot/DotSky.swift e MeteorTrail.swift, célula por célula:
// mudou lá, mude aqui. `scripts/check-sky.sh` compara os dois.
'use strict';

const CELL = 9, DIAMETERS = [0, 1.4, 2.4, 3.6, 5], STILL = 2.5;
const BAYER = [0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5];

// Inteiros de 32 bits sem sinal, como o UInt32 do Swift.
function hash(x, y) {
  let h = (Math.imul(x, 374761393) + Math.imul(y, 668265263)) >>> 0;
  h = Math.imul(h ^ (h >>> 13), 1274126177) >>> 0;
  return ((h ^ (h >>> 16)) >>> 0) / 4294967296;
}

function noise(x, y) {
  const i = Math.floor(x), j = Math.floor(y), u = x - i, v = y - j;
  const su = u * u * (3 - 2 * u), sv = v * v * (3 - 2 * v);
  const top = hash(i, j) * (1 - su) + hash(i + 1, j) * su;
  const bottom = hash(i, j + 1) * (1 - su) + hash(i + 1, j + 1) * su;
  return top * (1 - sv) + bottom * sv;
}

/** Luz do Saturno, em raios do planeta. `null` fora dele, 0 no halo escuro em volta. */
function saturn(dx, dy, t) {
  if (Math.abs(dx) >= 2.1 || Math.abs(dy) >= 2.1) return null;
  const a = 0.42, u = dx * Math.cos(a) + dy * Math.sin(a), v = dy * Math.cos(a) - dx * Math.sin(a);
  const d2 = dx * dx + dy * dy;
  const e = Math.sqrt((u / 1.95) * (u / 1.95) + (v / 0.5) * (v / 0.5));
  if (e > 0.8 && e < 1 && (v > 0 || d2 > 1.12)) {
    const turn = Math.atan2(v / 0.5, u / 1.95) - t * 0.25;
    return 0.74 + 0.22 * Math.sin(turn * 5) * Math.sin(turn * 3 + 1);
  }
  if (v > 0 && e > 0.62 && e < 1.2 && d2 < 1) return 0;
  if (d2 >= 1) return d2 < 1.6 || (e < 1.25 && e > 0.6) ? 0 : null;
  const z = Math.sqrt(1 - d2);
  const shade = Math.max(0, -0.5 * u - 0.55 * v + 0.67 * z);
  return 0.16 + shade * (0.32 + 0.6 * noise(Math.atan2(u, z) * 2.2 + t * 0.12, v * 3.4));
}

class DotSky {
  constructor(columns, rows) {
    const small = Math.min(columns, rows);
    this.columns = columns;
    this.rows = rows;
    this.moon = { x: columns * 0.12, y: rows * 0.28, r: Math.max(4, small * 0.11) };
    this.planet = { x: columns * 0.86, y: rows * 0.82, r: Math.max(6, small * 0.17) };
    /** Onde fica o texto, em células: ali o céu apaga. */
    this.quiet = null;
    /** Linhas em que o céu se desfaz no pé da página (0 no app, que não rola). */
    this.fade = 0;
  }

  isPlanet(column, row) {
    const p = this.planet;
    return saturn((column - p.x) / p.r, (row - p.y) / p.r, 0) > 0;
  }

  level(column, row, t) {
    const calm = this.calmness(column, row);
    if (calm <= 0) return 0;
    const p = this.planet;
    const light = saturn((column - p.x) / p.r, (row - p.y) / p.r, t) ?? this.moonLight(column, row) ?? this.skyLight(column, row, t);
    const dither = BAYER[(row & 3) * 4 + (column & 3)] / 16;
    return Math.min(4, Math.max(0, Math.trunc(light * calm * 4 + dither * 0.9)));
  }

  calmness(x, y) {
    const foot = this.fade ? Math.min(1, (this.rows - 1 - y) / this.fade) : 1, q = this.quiet;
    if (!q) return foot;
    const dx = Math.max(q.left - x, 0, x - q.right), dy = Math.max(q.top - y, 0, y - q.bottom);
    return Math.min(foot, Math.sqrt(dx * dx + dy * dy) / 5);
  }

  moonLight(x, y) {
    const dx = (x - this.moon.x) / this.moon.r, dy = (y - this.moon.y) / this.moon.r;
    const d = Math.sqrt(dx * dx + dy * dy);
    if (d >= 1) return d < 1.35 ? 0 : null;
    const cut = Math.sqrt((dx - 0.5) * (dx - 0.5) + dy * dy);
    return cut < 0.95 ? 0 : 0.3 + Math.min(0.6, (cut - 0.95) * 1.5);
  }

  skyLight(column, row, t) {
    const h = hash(column, row);
    if (h < 0.011) {
      const size = hash(column + 91, row - 37);
      return 0.2 + size * size * 0.5 + 0.16 * Math.sin(t * (0.5 + size) + h * 4000);
    }
    const dust = 0.65 * noise(column * 0.07 + t * 0.018, row * 0.1) + 0.35 * noise(column * 0.19 - t * 0.02, row * 0.23 + 40);
    const density = (dust - 0.62) * 2.4;
    if (density > 0 && hash(column - 17, row + 53) < density) return 0.22 + density * 0.7;
    return this.shootingStar(column, row, t);
  }

  shootingStar(x, y, t) {
    const period = 11, life = 1.3, phase = t % period;
    if (phase >= life) return 0;
    const n = Math.trunc(t / period);
    const x0 = (0.25 + 0.5 * hash(n, 7)) * this.columns, y0 = 0.04 * this.rows + 4 * hash(n, 11);
    const head = phase / life * 34;
    const along = (x - x0) * 0.894 + (y - y0) * 0.447, off = Math.abs((y - y0) * 0.894 - (x - x0) * 0.447);
    if (off >= 0.5 || along > head || along <= head - 11 || along <= 0) return 0;
    return (1 - (head - along) / 11) * (1 - phase / life * 0.5);
  }
}

/** O risco do mouse: acende pontos da própria grade, que esfriam até sumir. */
class MeteorTrail {
  constructor() { this.heat = new Map(); this.last = null; }

  follow(x, y) {
    const from = this.last;
    if (!from) { this.last = { x, y }; return; }
    const dx = x - from.x, dy = y - from.y, distance = Math.hypot(dx, dy);
    if (distance >= 45) { this.last = { x, y }; return; }
    if (distance < 1) return;
    const steps = Math.trunc(distance);
    for (let i = 1; i <= steps; i++) this.pass(from.x + dx * i / distance, from.y + dy * i / distance);
    this.last = { x: from.x + dx * steps / distance, y: from.y + dy * steps / distance };
  }

  step(elapsed) {
    for (const [key, cell] of this.heat) if ((cell.heat -= elapsed / 0.6) <= 0) this.heat.delete(key);
  }

  level(cell) {
    return cell.heat > hash(cell.column + 5, cell.row + 71) * 0.55 ? Math.min(4, 1 + Math.trunc(cell.heat * 3.4)) : 0;
  }

  warm(column, row, heat) {
    const key = column + ',' + row, cell = this.heat.get(key);
    if (!cell) this.heat.set(key, { column, row, heat });
    else cell.heat = Math.max(cell.heat, heat);
  }

  pass(x, y) {
    const column = Math.floor(x), row = Math.floor(y);
    this.warm(column, row, 1);
    for (let r = row - 3; r <= row + 3; r++) {
      for (let c = column - 3; c <= column + 3; c++) {
        if (hash(c + 211, r - 97) < 0.09) this.warm(c, r, 0.72 - 0.12 * Math.max(Math.abs(c - column), Math.abs(r - row)));
      }
    }
  }
}

if (typeof module !== 'undefined') module.exports = { DotSky, MeteorTrail, hash, noise, saturn };
