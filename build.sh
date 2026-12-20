#!/bin/zsh
# Compila e empacota o Clean+.app em ./build
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release
BIN="$(swift build -c release --show-bin-path)/CleanPlus"

APP="build/Clean+.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
touch build/.metadata_never_index  # Spotlight não indexa a pasta de compilação
cp "$BIN" "$APP/Contents/MacOS/CleanPlus"
cp Resources/Info.plist "$APP/Contents/Info.plist"
# Ícone em camadas (Icon Composer): o Dock troca sozinho entre claro, escuro, transparente e colorido.
# Sem o actool (Xcode), usa o .icns fixo.
if xcrun --find actool >/dev/null 2>&1 && xcrun actool Resources/AppIcon.icon \
     --compile "$APP/Contents/Resources" --platform macosx --minimum-deployment-target 14.0 \
     --app-icon AppIcon --output-partial-info-plist build/icon-partial.plist >/dev/null; then
  echo "Ícone compilado (Assets.car)"
else
  cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
  echo "actool indisponível: usando AppIcon.icns fixo"
fi

# Assina com o certificado Apple Development do Mac (identidade estável: o macOS
# mantém permissões como o Acesso Total ao Disco entre builds). Sem ele, ad-hoc.
IDENTITY="$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/ {print $2; exit}')"
if [[ -n "$IDENTITY" ]]; then
  codesign --force --timestamp=none --sign "$IDENTITY" "$APP"
  echo "Assinado com: $IDENTITY"
else
  codesign --force --sign - "$APP"
  echo "Assinatura ad-hoc (permissões do macOS se perdem a cada build)"
fi
echo "Pronto: $APP"

# ./build.sh --instalar → copia para /Applications (fecha a versão aberta antes)
if [[ "${1:-}" == "--instalar" ]]; then
  pkill -f "Clean\+.app/Contents/MacOS/CleanPlus" 2>/dev/null || true
  # versões antigas, de quando o app se chamava Atualizador (mesmo identificador)
  pkill -f "Atualizador.app/Contents/MacOS/Atualizador" 2>/dev/null || true
  sleep 1
  [[ -d /Applications/Atualizador.app ]] && mv /Applications/Atualizador.app ~/.Trash/"Atualizador antigo $(date +%s).app"
  rm -rf "/Applications/Clean+.app"
  ditto "$APP" "/Applications/Clean+.app"
  # tira a cópia da pasta build para o Mac não mostrar o app duas vezes (Launchpad/Spotlight)
  rm -rf "$APP"
  echo "Instalado: /Applications/Clean+.app"
fi
