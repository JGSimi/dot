#!/bin/zsh
# Regras fixas de interface (skill interface). Falha se alguma voltar.
cd "$(dirname "$0")/.."
fail=0
check() {  # descrição, padrão
  local hits
  hits=$(grep -nE "$2" Sources/Dot/*.swift | grep -v "Sources/Dot/Theme.swift" | grep -v "check-ui: ok")
  if [[ -n "$hits" ]]; then print -r -- "✗ $1"; print -r -- "$hits"; fail=1; fi
}
check "Raio solto: use Radius.*" 'cornerRadius = [0-9]|xRadius: [0-9]|cornerWidth: [0-9]'
check "Texto com pouco contraste (< 4,5:1): use Theme.textSecondary" '(textColor = |foregroundColor: )NSColor\(white: 1, alpha: 0\.[0-5][0-9]*\)'
check "Ícone com pouco contraste (< 3:1): use Theme.icon ou Theme.iconMuted" 'contentTintColor = NSColor\(white: 1, alpha: 0\.([0-3][0-9]*|4[0-7]?)\)'
check "Texto em caixa alta" '\.uppercased\(\)' 
check "Nome provisório Sessão N na interface" '"Sessão \\\([a-z]+\)"'
exit $fail
