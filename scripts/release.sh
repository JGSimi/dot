#!/bin/zsh
# Gera dist/Dot.dmg pronto para distribuir: build universal (Apple Silicon + Intel), assinatura Developer ID
# com runtime reforçado, notarização na Apple e carimbo (staple).
#
# Uso: scripts/release.sh [versão]           ex.: scripts/release.sh 0.1.0
# Antes, uma vez por máquina, salve a credencial de notarização no Keychain:
#   xcrun notarytool store-credentials dot-notary --apple-id <seu Apple ID> --team-id <Team ID>
# (a senha é uma "senha de app" criada em account.apple.com).
# Atualização automática (Sparkle): além do DMG, grava docs/appcast.xml apontando para
# releases/download/v<versão>/Dot.dmg, assinado com a chave EdDSA do Keychain (criada uma vez com
# .build/artifacts/sparkle/Sparkle/bin/generate_keys; a pública fica em SUPublicEDKey no Info.plist).
# O appcast só chega aos usuários com o push de docs/, depois do gh release create.
# Variáveis: DOT_SIGN_ID (identidade; padrão: o primeiro "Developer ID Application" do Keychain),
#            DOT_NOTARY_PROFILE (padrão: dot-notary), DOT_SKIP_NOTARIZE=1 (só assina, sem appcast),
#            DOT_NOTES (o que mudou; vai no aviso de atualização, que mostra texto simples: sem HTML).
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:-$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Resources/Info.plist)}"
PROFILE="${DOT_NOTARY_PROFILE:-dot-notary}"
SIGN_ID="${DOT_SIGN_ID:-$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application:[^"]*\)".*/\1/p' | head -1)}"
[[ -n "$SIGN_ID" ]] || { echo "Nenhum certificado Developer ID Application no Keychain." >&2; exit 1; }

SPARKLE=.build/artifacts/sparkle/Sparkle
FEED="https://jgsimi.github.io/dot/appcast.xml"
PUBKEY="$(/usr/libexec/PlistBuddy -c 'Print SUPublicEDKey' Resources/Info.plist 2>/dev/null || true)"
if [[ -z "${DOT_SKIP_NOTARIZE:-}" ]]; then
    [[ -n "$PUBKEY" ]] || { echo "Falta SUPublicEDKey no Info.plist. Crie as chaves uma vez com $SPARKLE/bin/generate_keys" >&2; exit 1; }
    # A chave do Keychain tem de ser o par da pública que os apps instalados conhecem; senão eles recusam a versão.
    [[ "$("$SPARKLE/bin/generate_keys" -p 2>/dev/null)" == "$PUBKEY" ]] || {
        echo "A chave EdDSA do Keychain não confere com SUPublicEDKey do Info.plist." >&2; exit 1; }
fi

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
BUILD="$(git rev-list --count HEAD 2>/dev/null || echo 1)"
/usr/libexec/PlistBuddy -c "Set CFBundleVersion $BUILD" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Add SUFeedURL string $FEED" "$APP/Contents/Info.plist"

# Sparkle em Contents/Frameworks. O Dot não usa sandbox: os serviços XPC do Sparkle não são necessários.
mkdir -p "$APP/Contents/Frameworks"
SPK="$APP/Contents/Frameworks/Sparkle.framework"
ditto "$SPARKLE/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework" "$SPK"
rm -rf "$SPK/Versions/B/XPCServices" "$SPK/XPCServices"
install_name_tool -add_rpath @executable_path/../Frameworks "$APP/Contents/MacOS/Dot"

echo "› Assinando com: $SIGN_ID"
# De dentro para fora, sem --deep; as entitlements são só do app.
for item in "$SPK/Versions/B/Autoupdate" "$SPK/Versions/B/Updater.app" "$SPK"; do
    codesign --force --timestamp --options runtime --sign "$SIGN_ID" "$item"
done
codesign --force --timestamp --options runtime --entitlements Resources/Dot.entitlements --sign "$SIGN_ID" "$APP"
codesign --verify --strict --verbose=2 "$APP"

notarize() {  # arquivo; falha se a Apple não aceitar
    local out
    out=$(xcrun notarytool submit "$1" --keychain-profile "$PROFILE" --wait 2>&1) || { echo "$out"; exit 1; }
    echo "$out" | tail -3
    grep -q "status: Accepted" <<<"$out" || { echo "Notarização recusada: veja 'xcrun notarytool log <id> --keychain-profile $PROFILE'"; exit 1; }
}

# O app recebe o selo dele antes de entrar no DMG: assim abre na primeira vez mesmo sem internet.
if [[ -z "${DOT_SKIP_NOTARIZE:-}" ]]; then
    echo "› Notarizando o app (pode levar alguns minutos)"
    ZIP="$(mktemp -d)/Dot.zip"
    ditto -c -k --keepParent "$APP" "$ZIP"
    notarize "$ZIP"
    xcrun stapler staple "$APP"
    rm -f "$ZIP"
fi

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

echo "› Notarizando o DMG"
notarize dist/Dot.dmg
xcrun stapler staple dist/Dot.dmg
spctl --assess --type open --context context:primary-signature --verbose=2 dist/Dot.dmg
spctl --assess --type exec --verbose=2 "$APP"

# Depois do selo: o staple muda o DMG, e a assinatura do Sparkle é do arquivo final.
echo "› Gerando docs/appcast.xml"
SIG="$("$SPARKLE/bin/sign_update" dist/Dot.dmg)"
[[ "$SIG" == *edSignature* ]] || { echo "sign_update falhou: $SIG" >&2; exit 1; }
cat > docs/appcast.xml <<APPCAST
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Dot</title>
    <link>$FEED</link>
    <item>
      <title>Dot $VERSION</title>
      <pubDate>$(LC_ALL=C date -u "+%a, %d %b %Y %H:%M:%S +0000")</pubDate>
      <sparkle:version>$BUILD</sparkle:version>
      <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>
      <description sparkle:format="plain-text"><![CDATA[${DOT_NOTES:-Dot $VERSION}]]></description>
      <enclosure url="https://github.com/JGSimi/dot/releases/download/v$VERSION/Dot.dmg" type="application/octet-stream" $SIG />
    </item>
  </channel>
</rss>
APPCAST
echo "OK: dist/Dot.dmg ($VERSION), app e DMG notarizados e com selo; docs/appcast.xml pronto (build $BUILD)"
