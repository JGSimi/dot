#!/bin/zsh
# O céu do site (docs/sky.js) tem de dar os mesmos pontos que o do app (DotSky.swift).
cd "$(dirname "$0")/.."
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
{ echo "import CoreGraphics"; cat Sources/Dot/DotSky.swift -; } > "$tmp/sky.swift" <<'SWIFT'
for (c, r) in [(160, 100), (44, 90)] {
    for t in [0.6, 2.5, 47.3] {
        var sky = DotSky(columns: c, rows: r)
        sky.quiet = CGRect(x: 10, y: 20, width: 15, height: 12)
        for y in 0..<r { print((0..<c).map { String(sky.level($0, y, at: t)) + (sky.isPlanet($0, y) ? "p" : "") }.joined()) }
    }
}
SWIFT
swift - < "$tmp/sky.swift" > "$tmp/app.txt" || exit 1
node -e '
const { DotSky } = require("./docs/sky.js");
for (const [c, r] of [[160, 100], [44, 90]]) for (const t of [0.6, 2.5, 47.3]) {
  const sky = new DotSky(c, r);
  sky.quiet = { left: 10, top: 20, right: 25, bottom: 32 };
  for (let y = 0; y < r; y++) console.log([...Array(c).keys()].map((x) => sky.level(x, y, t) + (sky.isPlanet(x, y) ? "p" : "")).join(""));
}' > "$tmp/site.txt" || exit 1
if cmp -s "$tmp/app.txt" "$tmp/site.txt"; then echo "✓ céu do site igual ao do app ($(wc -l < "$tmp/app.txt" | tr -d ' ') linhas)"
else echo "✗ docs/sky.js e DotSky.swift divergem"; diff "$tmp/app.txt" "$tmp/site.txt" | head -20; exit 1; fi
