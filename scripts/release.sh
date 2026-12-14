#!/bin/zsh
# Gera dist/Dot.dmg pronto para distribuir: build universal (Apple Silicon + Intel), assinatura Developer ID
# com runtime reforçado, notarização na Apple e carimbo (staple).
#
# Uso: scripts/release.sh [versão]           ex.: scripts/release.sh 0.1.0
# Antes, uma vez por máquina, salve a credencial de notarização no Keychain:
#   xcrun notarytool store-credentials dot-notary --apple-id <seu Apple ID> --team-id <Team ID>
# (a senha é uma "senha de app" criada em account.apple.com).
# Variáveis: DOT_SIGN_ID (identidade; padrão: o primeiro "Developer ID Application" do Keychain),
#            DOT_NOTARY_PROFILE (padrão: dot-notary), DOT_SKIP_NOTARIZE=1 (só assina).
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:-$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Resources/Info.plist)}"
PROFILE="${DOT_NOTARY_PROFILE:-dot-notary}"
SIGN_ID="${DOT_SIGN_ID:-$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application:[^"]*\)".*/\1/p' | head -1)}"
[[ -n "$SIGN_ID" ]] || { echo "Nenhum certificado Developer ID Application no Keychain." >&2; exit 1; }

if [[ -z "${DOT_SKIP_NOTARIZE:-}" ]] && ! xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null 2>&1; then
    echo "Falta a credencial de notarização \"$PROFILE\". Rode antes:" >&2
    echo "  xcrun notarytool store-credentials $PROFILE --apple-id <Apple ID> --team-id <Team ID>" >&2
    exit 1
fi

echo "› Compilando $VERSION (arm64 + x86_64)"
swift build -c release --arch arm64 --arch x86_64
BIN="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/Dot"

APP="dist/Dot.app"
rm -rf dist && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Dot"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/"
/usr/libexec/PlistBuddy -c "Set CFBundleShortVersionString $VERSION" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set CFBundleVersion $(git rev-list --count HEAD 2>/dev/null || echo 1)" "$APP/Contents/Info.plist"

echo "› Assinando com: $SIGN_ID"
codesign --force --timestamp --options runtime --entitlements Resources/Dot.entitlements --sign "$SIGN_ID" "$APP"
codesign --verify --strict --verbose=2 "$APP"

echo "› Montando o DMG"
STAGE="$(mktemp -d)"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Aplicativos"
hdiutil create -volname "Dot" -srcfolder "$STAGE" -ov -format UDZO "dist/Dot.dmg" >/dev/null
rm -rf "$STAGE"
codesign --force --timestamp --sign "$SIGN_ID" dist/Dot.dmg

if [[ -n "${DOT_SKIP_NOTARIZE:-}" ]]; then
    echo "OK (sem notarização): dist/Dot.dmg"; exit 0
fi

echo "› Notarizando (pode levar alguns minutos)"
xcrun notarytool submit dist/Dot.dmg --keychain-profile "$PROFILE" --wait
xcrun stapler staple dist/Dot.dmg
spctl --assess --type open --context context:primary-signature --verbose=2 dist/Dot.dmg
echo "OK: dist/Dot.dmg ($VERSION), assinado e notarizado"
