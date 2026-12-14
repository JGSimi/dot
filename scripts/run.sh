#!/bin/zsh
# Recompila, fecha TODAS as janelas do Dot e abre de novo. Uso: scripts/run.sh [pasta]
set -euo pipefail
cd "$(dirname "$0")/.."
scripts/build-app.sh release
# Dentro do próprio Dot, relançar mataria a janela desta sessão (e todas as outras).
if [[ "${TERM_PROGRAM:-}" == "Dot" ]]; then
  echo "Compilado. Você está dentro do Dot: relance de fora (Terminal) com scripts/run.sh"
  exit 0
fi
pkill -x Dot 2>/dev/null && sleep 0.5 || true
if [[ $# -gt 0 ]]; then
  open -n build/Dot.app --args --dir "$1"
else
  open -n build/Dot.app
fi
