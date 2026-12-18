// Desenha a página: céu do topo, nome, números e as cenas de cada recurso, tudo na mesma grade de pontos.
'use strict';

(() => {
  const css = getComputedStyle(document.documentElement);
  const ACCENT = css.getPropertyValue('--accent').trim();
  const still = matchMedia('(prefers-reduced-motion: reduce)');
  const finePointer = matchMedia('(hover: hover) and (pointer: fine)');

  /** Ajusta o canvas à tela e devolve o contexto em pixels de CSS. */
  function fit(canvas, width, height) {
    const scale = window.devicePixelRatio || 1;
    canvas.width = Math.round(width * scale);
    canvas.height = Math.round(height * scale);
    const ctx = canvas.getContext('2d');
    ctx.setTransform(scale, 0, 0, scale, 0, 0);
    return ctx;
  }

  function dot(path, x, y, d) {
    path.moveTo(x + d / 2, y);
    path.arc(x, y, d / 2, 0, Math.PI * 2);
  }

  // MARK: Céu

  const hero = document.querySelector('.hero'), text = document.querySelector('.intro');
  const skyCanvas = document.querySelector('.sky'), trailCanvas = document.querySelector('.trail');
  let sky, skyCtx, trailCtx, width = 0, height = 0;

  function layoutSky() {
    const box = hero.getBoundingClientRect(), t = text.getBoundingClientRect();
    width = box.width;
    height = box.height;
    skyCtx = fit(skyCanvas, width, height);
    trailCtx = fit(trailCanvas, width, height);
    const columns = Math.ceil(width / CELL), rows = Math.ceil(height / CELL);
    sky = new DotSky(columns, rows);
    sky.fade = width >= 900 ? 14 : 6;
    const bottom = (t.bottom - box.top) / CELL;
    sky.quiet = { left: (t.left - box.left) / CELL - 1, right: (t.right - box.left) / CELL, top: (t.top - box.top) / CELL - 1, bottom };
    if (width >= 900) {
      // Saturno ao lado do texto, inteiro na tela.
      const r = Math.min(rows * 0.2, columns * 0.125);
      sky.planet = { x: Math.min(columns * 0.73, sky.quiet.right + r * 2.1 + (columns - sky.quiet.right - r * 2.1) * 0.35), y: rows * 0.52, r };
      sky.moon = { x: columns * 0.53, y: rows * 0.17, r: Math.max(4, rows * 0.055) };
    } else {
      // Saturno embaixo do texto, no espaço que sobra.
      const r = Math.min(columns * 0.24, (rows - bottom) * 0.32);
      sky.planet = { x: columns * 0.5, y: bottom + (rows - bottom) * 0.47, r };
      sky.moon = { x: columns * 0.86, y: 7, r: 4 };
    }
  }

  function drawSky(t) {
    const stars = new Path2D(), planet = new Path2D();
    for (let row = 0; row < sky.rows; row++) {
      for (let column = 0; column < sky.columns; column++) {
        const level = sky.level(column, row, t);
        if (level) dot(sky.isPlanet(column, row) ? planet : stars, (column + 0.5) * CELL, (row + 0.5) * CELL, DIAMETERS[level]);
      }
    }
    skyCtx.clearRect(0, 0, width, height);
    skyCtx.fillStyle = 'rgba(255, 255, 255, 0.34)';
    skyCtx.fill(stars);
    skyCtx.globalAlpha = 0.9;
    skyCtx.fillStyle = ACCENT;
    skyCtx.fill(planet);
    skyCtx.globalAlpha = 1;
  }

  // MARK: Meteoro do mouse

  const trail = new MeteorTrail();
  let trailFrame = 0, trailTime = 0;

  function drawTrail(now) {
    trailFrame = 0;
    if (now - trailTime >= 30) {
      trail.step(Math.min(0.1, (now - trailTime) / 1000));
      trailTime = now;
      const path = new Path2D();
      for (const cell of trail.heat.values()) {
        // Passa por trás do Saturno e apaga perto do texto, como as estrelas.
        const level = Math.min(trail.level(cell), Math.round(sky.calmness(cell.column, cell.row) * 4));
        if (level > 0 && !sky.isPlanet(cell.column, cell.row)) dot(path, (cell.column + 0.5) * CELL, (cell.row + 0.5) * CELL, DIAMETERS[level]);
      }
      trailCtx.clearRect(0, 0, width, height);
      trailCtx.fillStyle = 'rgba(255, 255, 255, 0.42)';
      trailCtx.fill(path);
    }
    if (trail.heat.size) trailFrame = requestAnimationFrame(drawTrail);
  }

  hero.addEventListener('pointermove', (event) => {
    if (still.matches || !finePointer.matches) return;
    const box = hero.getBoundingClientRect();
    trail.follow((event.clientX - box.left) / CELL, (event.clientY - box.top) / CELL);
    if (trail.heat.size && !trailFrame) {
      trailTime = performance.now();
      trailFrame = requestAnimationFrame(drawTrail);
    }
  });
  hero.addEventListener('pointerleave', () => { trail.last = null; });

  // MARK: Nome e números

  const GLYPHS = {
    D: ['oooo.', 'o...o', 'o...o', 'o...o', 'o...o', 'o...o', 'oooo.'],
    o: ['.....', '.....', '.ooo.', 'o...o', 'o...o', 'o...o', '.ooo.'],
    t: ['.o...', '.o...', 'oooo.', '.o...', '.o...', '.o..o', '..oo.'],
    1: ['..o..', '.oo..', '..o..', '..o..', '..o..', '..o..', '.ooo.'],
    2: ['.ooo.', 'o...o', '....o', '...o.', '..o..', '.o...', 'ooooo'],
    3: ['ooooo', '...o.', '..o..', '...o.', '....o', 'o...o', '.ooo.'],
  };

  function drawWord(canvas) {
    const word = canvas.dataset.word, pitch = Number(canvas.dataset.pitch), path = new Path2D();
    const w = (word.length * 6 - 1) * pitch, h = 7 * pitch;
    canvas.style.width = w + 'px';
    canvas.style.height = h + 'px';
    const ctx = fit(canvas, w, h);
    [...word].forEach((letter, i) => GLYPHS[letter].forEach((line, row) => [...line].forEach((mark, column) => {
      if (mark === 'o') dot(path, (i * 6 + column + 0.5) * pitch, (row + 0.5) * pitch, pitch * 0.82);
    })));
    ctx.fillStyle = getComputedStyle(canvas).color;
    ctx.fill(path);
  }

  // MARK: Cenas dos recursos

  const COLUMNS = 27, ROWS = 13;
  const ease = (x) => { const k = Math.min(1, Math.max(0, x)); return k * k * (3 - 2 * k); };

  /** Lousa de uma cena: cada célula guarda tamanho (1 a 4) e se está em laranja. */
  class Board {
    constructor() { this.cells = new Map(); }
    set(x, y, level = 3, hot = false) {
      x = Math.round(x); y = Math.round(y);
      if (x >= 0 && y >= 0 && x < COLUMNS && y < ROWS) this.cells.set(y * COLUMNS + x, { x, y, level, hot });
    }
    row(x, y, length, level, hot) { for (let i = 0; i < length; i++) this.set(x + i, y, level, hot); }
    box(x, y, w, h, level, hot) {
      for (let i = 0; i < w; i++) { if (i && i < w - 1) { this.set(x + i, y, level, hot); this.set(x + i, y + h - 1, level, hot); } }
      for (let j = 1; j < h - 1; j++) { this.set(x, y + j, level, hot); this.set(x + w - 1, y + j, level, hot); }
    }
  }

  const SCENES = {
    // Quatro sessões; a atual acende e troca.
    sessions(b, t) {
      const current = Math.floor(t / 1.6) % 4;
      for (let i = 0; i < 4; i++) {
        const x = i * 7, on = i === current;
        for (let r = 0; r < 5; r++) for (let c = 0; c < 5; c++) {
          const corner = (r === 0 || r === 4) && (c === 0 || c === 4);
          if (!corner) b.set(x + c, 4 + r, on ? 4 : 2, on);
        }
      }
    },
    // A sessão fecha e a conversa volta; o projeto fixo não sai da lateral.
    pinned(b, t) {
      const phase = t % 6, open = phase < 3 ? 1 : phase < 3.6 ? 1 - ease((phase - 3) / 0.6) : ease((phase - 4.6) / 0.8);
      for (let i = 0; i < 3; i++) for (let r = 0; r < 3; r++) for (let c = 0; c < 3; c++) b.set(c, 1 + i * 4 + r, i === 1 ? 4 : 2, i === 1);
      b.box(6, 0, 21, 13, open > 0.5 ? 3 : 1);
      const left = Math.round(open * 36);
      let before = 0;
      [[3, 11], [5, 15], [7, 6], [9, 4]].forEach(([y, length]) => { b.row(9, y, Math.min(length, Math.max(0, left - before)), 2); before += length; });
    },
    // O que se digita deixa só a sessão procurada na lista.
    search(b, t) {
      const phase = t % 5, typed = phase < 4.6 ? Math.min(5, Math.max(0, Math.floor((phase - 0.6) * 4))) : 0, found = typed === 5;
      b.box(0, 0, 27, 5, 3);
      b.row(3, 2, typed, 4);
      [13, 9, 16].forEach((length, i) => {
        const y = 7 + i * 2, hit = i === 1;
        b.set(2, y, found && !hit ? 1 : 3, found && hit);
        b.row(4, y, length, found ? (hit ? 4 : 1) : 2, found && hit);
      });
    },
    // Um arquivo sai da árvore e entra no prompt.
    files(b, t) {
      const phase = t % 5, go = ease((phase - 1) / 1.2), back = phase > 4.6;
      [[0, 7], [2, 6], [2, 8], [4, 5], [2, 4], [0, 6]].forEach(([indent, length], i) => {
        const y = 1 + i * 2, picked = i === 2;
        b.set(indent, y, 3, picked && !back);
        b.row(indent + 2, y, length, 2, picked && !back);
      });
      b.box(15, 3, 12, 7, 2);
      b.set(17, 5, 3); b.set(18, 6, 3); b.set(17, 7, 3);
      if (phase > 1 && !back) b.row(4 + go * 16, 5 + go, 5, 4, true);
    },
    // Duas sessões ligadas: a mensagem vai e volta pela linha.
    workflow(b, t) {
      b.box(0, 0, 11, 6, 3); b.row(2, 2, 5, 2); b.row(2, 3, 7, 1);
      b.box(16, 7, 11, 6, 3); b.row(18, 9, 6, 2); b.row(18, 10, 4, 1);
      const path = [[11, 3], [12, 3], [13, 3], [13, 4], [13, 5], [13, 6], [13, 7], [13, 8], [13, 9], [13, 10], [14, 10], [15, 10]];
      path.forEach(([x, y]) => b.set(x, y, 2));
      const phase = t % 4, head = (phase < 2 ? ease(phase / 1.3) : 1 - ease((phase - 2) / 1.3)) * (path.length - 1);
      path.forEach(([x, y], i) => { const far = Math.abs(i - head); if (far < 1.6) b.set(x, y, far < 0.8 ? 4 : 3, true); });
    },
    // O terminal escreve à esquerda e a página aparece à direita.
    localhost(b, t) {
      const phase = t % 6, typed = Math.floor(Math.min(phase, 2.4) * 10);
      b.box(0, 0, 13, 13, 2); b.box(14, 0, 13, 13, 2);
      let left = typed;
      [[2, 8], [4, 5], [6, 7], [8, 4]].forEach(([y, length]) => { b.row(2, y, Math.min(length, Math.max(0, left)), 3); left -= length; });
      b.row(16, 2, 9, 1);
      const shown = phase < 5.6 ? ease((phase - 2.4) / 0.8) : 1 - ease((phase - 5.6) / 0.4);
      const level = Math.round(shown * 4);
      if (level) {
        for (let y = 4; y < 8; y++) b.row(16, y, 9, level, true);
        b.row(16, 9, 9, Math.min(2, level)); b.row(16, 10, 6, Math.min(2, level));
      }
    },
    // Teia de notas: uma nota nova se espalha pelas ligações.
    brain(b, t) {
      const nodes = [[13, 6, 0], [6, 3, 1], [20, 2, 1], [21, 9, 1], [8, 10, 1], [1, 1, 2], [1, 7, 2], [25, 5, 2], [14, 11, 2]];
      const links = [[0, 1], [0, 2], [0, 3], [0, 4], [1, 5], [1, 6], [2, 7], [3, 7], [4, 8], [3, 8]];
      const wave = (t % 4) * 1.5 - 0.5;
      links.forEach(([i, j]) => {
        const [x0, y0] = nodes[i], [x1, y1] = nodes[j], n = Math.max(Math.abs(x1 - x0), Math.abs(y1 - y0));
        for (let k = 1; k < n; k++) b.set(x0 + (x1 - x0) * k / n, y0 + (y1 - y0) * k / n, 1.5);
      });
      nodes.forEach(([x, y, far]) => {
        const hot = Math.abs(wave - far) < 0.6;
        b.set(x, y, 4, hot);
        if (far < 2) [[1, 0], [-1, 0], [0, 1], [0, -1]].forEach(([dx, dy]) => b.set(x + dx, y + dy, far ? 3 : 4, hot));
      });
    },
  };

  function drawScene(scene, t) {
    const { ctx, pitch, draw } = scene, board = new Board(), off = new Path2D(), on = new Path2D(), hot = new Path2D();
    draw(board, t);
    for (let y = 0; y < ROWS; y++) for (let x = 0; x < COLUMNS; x++) {
      if (!board.cells.has(y * COLUMNS + x)) dot(off, (x + 0.5) * pitch, (y + 0.5) * pitch, pitch * 0.14);
    }
    for (const c of board.cells.values()) dot(c.hot ? hot : on, (c.x + 0.5) * pitch, (c.y + 0.5) * pitch, pitch * (0.1 + 0.15 * c.level));
    ctx.clearRect(0, 0, COLUMNS * pitch, ROWS * pitch);
    for (const [path, color] of [[off, 'rgba(255, 255, 255, 0.22)'], [on, 'rgba(255, 255, 255, 0.62)'], [hot, ACCENT]]) {
      ctx.fillStyle = color;
      ctx.fill(path);
    }
  }

  const scenes = [...document.querySelectorAll('canvas[data-scene]')].map((canvas) => ({ canvas, draw: SCENES[canvas.dataset.scene], visible: false }));

  // MARK: Relógio

  let time = STILL, skyVisible = true, timer = 0;

  function draw() {
    if (skyVisible) drawSky(time);
    for (const scene of scenes) if (scene.visible) drawScene(scene, time);
  }

  /** 12 quadros por segundo, como no app; parado fora da vista ou com "Reduzir movimento". */
  function updateClock() {
    const runs = !document.hidden && !still.matches;
    if (runs && !timer) timer = setInterval(() => { time += 1 / 12; draw(); }, 1000 / 12);
    if (!runs) {
      clearInterval(timer);
      timer = 0;
      if (still.matches) { time = STILL; trail.heat.clear(); draw(); }
    }
  }

  function layout() {
    document.querySelectorAll('canvas[data-word]').forEach(drawWord);
    layoutSky();
    for (const scene of scenes) {
      const w = scene.canvas.clientWidth;
      scene.pitch = w / COLUMNS;
      scene.ctx = fit(scene.canvas, w, scene.pitch * ROWS);
      drawScene(scene, time);
    }
    draw();
  }

  const seen = new IntersectionObserver((entries) => {
    for (const { target, isIntersecting } of entries) {
      if (target === hero) skyVisible = isIntersecting;
      else scenes.find((s) => s.canvas === target).visible = isIntersecting;
    }
  });
  seen.observe(hero);
  scenes.forEach((s) => seen.observe(s.canvas));

  layout();
  new ResizeObserver(() => layout()).observe(hero);
  document.addEventListener('visibilitychange', updateClock);
  still.addEventListener('change', updateClock);
  updateClock();
})();
