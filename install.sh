#!/usr/bin/env bash
# Dictée locale pour Mac (whisper.cpp + Hammerspoon) — installation ou réparation.
#
#   curl -fsSL https://raw.githubusercontent.com/windfall-apps/dictee/main/install.sh | bash
#
# Relançable sans risque : ne réinstalle que ce qui manque, ne touche jamais
# à tes réglages (settings.local.lua), ton vocabulaire (vocab.local.txt) ni
# ton historique.
#
# Variables facultatives : DICTEE_DIR (dossier, défaut ~/Dictee),
# DICTEE_REPO (dépôt git, défaut windfall-apps/dictee).

INSTALL_VERSION=2

main() {
  set -euo pipefail
  local REPO_URL="${DICTEE_REPO:-https://github.com/windfall-apps/dictee.git}"
  local MODEL_URL_BASE="https://huggingface.co/ggerganov/whisper.cpp/resolve/main"

  say()  { printf '\n\033[1m→ %s\033[0m\n' "$*"; }
  fail() { printf '\n\033[31m✗ %s\033[0m\n' "$*" >&2; exit 1; }

  [ "$(uname -s)" = "Darwin" ] || fail "Cette dictée ne fonctionne que sur Mac."
  # Puce Apple ? (fiable même depuis un Terminal lancé sous Rosetta)
  local APPLE_SILICON=false
  [ "$(sysctl -n hw.optional.arm64 2>/dev/null || echo 0)" = "1" ] && APPLE_SILICON=true

  # 1. Homebrew ---------------------------------------------------------------
  find_brew() {
    if command -v brew >/dev/null 2>&1; then command -v brew
    elif [ -x /opt/homebrew/bin/brew ]; then echo /opt/homebrew/bin/brew
    elif [ -x /usr/local/bin/brew ]; then echo /usr/local/bin/brew
    elif [ -x "$HOME/.homebrew/bin/brew" ]; then echo "$HOME/.homebrew/bin/brew"
    fi
  }
  local BREW; BREW="$(find_brew)"
  if [ -z "$BREW" ]; then
    say "Installation de Homebrew (le mot de passe de ta session Mac va être demandé)"
    /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)" </dev/tty
    BREW="$(find_brew)"
    [ -n "$BREW" ] || fail "Homebrew ne s'est pas installé. Relance cette commande."
  fi
  eval "$("$BREW" shellenv)"
  local PREFIX; PREFIX="$("$BREW" --prefix)"
  say "Homebrew : $PREFIX"

  # 2. Le code ------------------------------------------------------------------
  local DIR
  local SRC="${BASH_SOURCE[0]:-}"
  if [ -n "$SRC" ] && [ -f "$SRC" ] && [ -f "$(cd "$(dirname "$SRC")" && pwd)/dictee.lua" ]; then
    DIR="$(cd "$(dirname "$SRC")" && pwd)"          # lancé depuis un dossier existant
    say "Dossier : $DIR"
  else
    DIR="${DICTEE_DIR:-$HOME/Dictee}"
    if [ -d "$DIR/.git" ]; then
      say "Mise à jour du code dans $DIR"
      git -C "$DIR" pull --ff-only --quiet || echo "  (mise à jour ignorée : fichiers modifiés sur ce Mac)"
    elif [ -e "$DIR" ] && [ -n "$(ls -A "$DIR" 2>/dev/null)" ]; then
      fail "$DIR existe déjà et n'est pas une installation de la dictée. Déplace-le ou choisis DICTEE_DIR."
    else
      say "Téléchargement du code dans $DIR"
      git clone --quiet "$REPO_URL" "$DIR"
    fi
  fi

  # 3. Outils -------------------------------------------------------------------
  say "Outils : whisper.cpp (transcription), sox (micro), Hammerspoon (raccourcis)"
  "$BREW" list whisper-cpp >/dev/null 2>&1 || "$BREW" install whisper-cpp
  "$BREW" list sox         >/dev/null 2>&1 || "$BREW" install sox
  if [ ! -d /Applications/Hammerspoon.app ] && [ ! -d "$HOME/Applications/Hammerspoon.app" ]; then
    "$BREW" install --cask hammerspoon
  fi
  local WHISPER="$PREFIX/bin/whisper-cli" REC="$PREFIX/bin/rec"
  [ -x "$WHISPER" ] || fail "whisper-cli introuvable dans $PREFIX/bin"
  [ -x "$REC" ]     || fail "rec (sox) introuvable dans $PREFIX/bin"
  [ -x "$PREFIX/bin/whisper-server" ] || echo "  (whisper-server absent : pas de texte en direct, la dictée marche quand même)"

  # 4. Modèle (gros fichier, téléchargé une fois) ------------------------------
  local MODEL_NAME LIVE_DEFAULT=true
  if $APPLE_SILICON; then
    MODEL_NAME="ggml-large-v3-turbo-q5_0.bin"   # ~550 Mo, puces Apple M1 et suivantes
  else
    MODEL_NAME="ggml-small-q5_1.bin"            # ~190 Mo, Mac Intel : plus léger, sans direct
    LIVE_DEFAULT=false
  fi
  mkdir -p "$DIR/models" "$DIR/tmp" "$DIR/historique"
  local MODEL="$DIR/models/$MODEL_NAME"
  if [ ! -s "$MODEL" ]; then
    say "Téléchargement du modèle de transcription ($MODEL_NAME)"
    curl -L --fail --progress-bar -o "$MODEL.part" "$MODEL_URL_BASE/$MODEL_NAME"
    mv "$MODEL.part" "$MODEL"
  fi

  # 5. Fichiers propres à ce Mac (jamais écrasés s'ils existent) ---------------
  cat > "$DIR/config.lua" <<EOF
-- Écrit par install.sh : chemins de ce Mac. Ne pas modifier à la main, relancer l'installeur.
return {
  install_version = $INSTALL_VERSION,
  rec     = "$REC",
  whisper = "$WHISPER",
  model   = "$MODEL",
  tmp     = "$DIR/tmp",
}
EOF
  if [ ! -f "$DIR/settings.local.lua" ]; then
    cat > "$DIR/settings.local.lua" <<EOF
-- Tes réglages. Les noms possibles sont en haut de dictee.lua (DEFAULTS).
-- Après modification : menu Hammerspoon > Reload Config.
return {
  LIVE = $LIVE_DEFAULT,          -- texte en direct pendant la dictée
  -- PREFERRED_MIC = "Jabra",  -- pour forcer un micro précis
  -- AUTO_SEND = false,        -- coller sans envoyer
}
EOF
  fi
  if [ ! -f "$DIR/vocab.local.txt" ]; then
    cat > "$DIR/vocab.local.txt" <<'EOF'
# Mots que la dictée doit bien écrire : noms propres, termes de métier…
# Écris-les en phrases ou séparés par des virgules. Pris en compte à la dictée suivante.
EOF
  fi

  # 6. Branchement dans Hammerspoon ---------------------------------------------
  mkdir -p "$HOME/.hammerspoon"
  local INIT="$HOME/.hammerspoon/init.lua" LINE="dofile(\"$DIR/dictee.lua\")"
  touch "$INIT"
  # Retire un ancien branchement vers une autre copie (sinon deux dictées en même temps).
  grep -v 'dictee\.lua")' "$INIT" > "$INIT.tmp" || true
  echo "$LINE" >> "$INIT.tmp"
  mv "$INIT.tmp" "$INIT"

  # 7. Test du modèle -------------------------------------------------------------
  say "Test de la transcription"
  "$PREFIX/bin/sox" -n -r 16000 -c 1 -b 16 "$DIR/tmp/test.wav" trim 0 1
  "$WHISPER" -m "$MODEL" -f "$DIR/tmp/test.wav" -l fr -nt -np >/dev/null 2>&1 \
    && echo "  OK" || fail "Le modèle ne se charge pas. Supprime $MODEL et relance."

  # 8. Démarrage ------------------------------------------------------------------
  pkill -x Hammerspoon 2>/dev/null && sleep 1 || true
  open -a Hammerspoon
  open "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility" 2>/dev/null || true

  cat <<MSG

$(printf '\033[1m')C'est installé.$(printf '\033[0m')

Reste à faire une seule fois :
  1. Réglages Système > Confidentialité et sécurité > Accessibilité :
     active « Hammerspoon » (la fenêtre vient de s'ouvrir).
  2. À la première dictée, autorise le micro pour Hammerspoon.
  3. Si une notification le demande, autorise aussi les notifications.

Utilisation : ⌘D puis garde ⌘ enfoncé en parlant, relâche ⌘ pour envoyer.
Échap annule. Le menu 🎙 en haut de l'écran garde tes dernières dictées.
Les mises à jour s'installent toutes seules.
MSG
}

main "$@"
