#!/usr/bin/env bash
# Murmur — local dictation for macOS (whisper.cpp + Hammerspoon): install or repair.
#
#   curl -fsSL https://raw.githubusercontent.com/jbmarchetti/murmur/main/install.sh | bash
#
# Safe to re-run: only installs what is missing, never touches your settings
# (settings.local.lua), your vocabulary (vocab.local.txt) or your history.
#
# Optional variables: DICTEE_DIR (folder, default ~/Murmur),
# DICTEE_REPO (git repository, default jbmarchetti/murmur).

INSTALL_VERSION=2

main() {
  set -euo pipefail
  local REPO_URL="${DICTEE_REPO:-https://github.com/jbmarchetti/murmur.git}"
  local MODEL_URL_BASE="https://huggingface.co/ggerganov/whisper.cpp/resolve/main"

  say()  { printf '\n\033[1m→ %s\033[0m\n' "$*"; }
  fail() { printf '\n\033[31m✗ %s\033[0m\n' "$*" >&2; exit 1; }

  [ "$(uname -s)" = "Darwin" ] || fail "Murmur only runs on macOS."
  # Apple chip? (reliable even from a Terminal running under Rosetta)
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
    say "Installing Homebrew (you will be asked for your Mac password)"
    /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)" </dev/tty
    BREW="$(find_brew)"
    [ -n "$BREW" ] || fail "Homebrew did not install. Run this command again."
  fi
  eval "$("$BREW" shellenv)"
  local PREFIX; PREFIX="$("$BREW" --prefix)"
  say "Homebrew : $PREFIX"

  # 2. Code ----------------------------------------------------------------------
  local DIR
  local SRC="${BASH_SOURCE[0]:-}"
  if [ -n "$SRC" ] && [ -f "$SRC" ] && [ -f "$(cd "$(dirname "$SRC")" && pwd)/dictee.lua" ]; then
    DIR="$(cd "$(dirname "$SRC")" && pwd)"          # run from an existing folder
    say "Folder: $DIR"
  else
    DIR="${DICTEE_DIR:-$HOME/Murmur}"
    if [ -d "$DIR/.git" ]; then
      say "Updating the code in $DIR"
      git -C "$DIR" pull --ff-only --quiet || echo "  (update skipped: files were changed on this Mac)"
    elif [ -e "$DIR" ] && [ -n "$(ls -A "$DIR" 2>/dev/null)" ]; then
      fail "$DIR already exists and is not a Murmur install. Move it or set DICTEE_DIR."
    else
      say "Downloading the code into $DIR"
      git clone --quiet "$REPO_URL" "$DIR"
    fi
  fi

  # 3. Tools ---------------------------------------------------------------------
  say "Tools: whisper.cpp (transcription), sox (microphone), Hammerspoon (shortcuts)"
  "$BREW" list whisper-cpp >/dev/null 2>&1 || "$BREW" install whisper-cpp
  "$BREW" list sox         >/dev/null 2>&1 || "$BREW" install sox
  if [ ! -d /Applications/Hammerspoon.app ] && [ ! -d "$HOME/Applications/Hammerspoon.app" ]; then
    "$BREW" install --cask hammerspoon
  fi
  local WHISPER="$PREFIX/bin/whisper-cli" REC="$PREFIX/bin/rec"
  [ -x "$WHISPER" ] || fail "whisper-cli not found in $PREFIX/bin"
  [ -x "$REC" ]     || fail "rec (sox) not found in $PREFIX/bin"
  [ -x "$PREFIX/bin/whisper-server" ] || echo "  (whisper-server missing: no live text, dictation still works)"

  # 4. Model (large file, downloaded once) -------------------------------------
  local MODEL_NAME LIVE_DEFAULT=true
  if $APPLE_SILICON; then
    MODEL_NAME="ggml-large-v3-turbo-q5_0.bin"   # ~550 MB, Apple M1 and later
  else
    MODEL_NAME="ggml-small-q5_1.bin"            # ~190 MB, Intel Macs: lighter, no live text
    LIVE_DEFAULT=false
  fi
  mkdir -p "$DIR/models" "$DIR/tmp" "$DIR/historique"
  local MODEL="$DIR/models/$MODEL_NAME"
  if [ ! -s "$MODEL" ]; then
    say "Downloading the transcription model ($MODEL_NAME)"
    curl -L --fail --progress-bar -o "$MODEL.part" "$MODEL_URL_BASE/$MODEL_NAME"
    mv "$MODEL.part" "$MODEL"
  fi

  # 5. Per-Mac files (never overwritten if they exist) ---------------------------
  cat > "$DIR/config.lua" <<EOF
-- Written by install.sh: paths on this Mac. Do not edit by hand, re-run the installer.
return {
  install_version = $INSTALL_VERSION,
  rec     = "$REC",
  whisper = "$WHISPER",
  model   = "$MODEL",
  tmp     = "$DIR/tmp",
}
EOF
  # Transcription language: the Mac's language if supported, English otherwise.
  local LANG_CODE
  LANG_CODE="$(defaults read -g AppleLanguages 2>/dev/null | tr -d ' ",()\n' | cut -c1-2 || true)"
  case "$LANG_CODE" in en|fr|es|de|it|pt|nl) ;; *) LANG_CODE=en ;; esac
  if [ ! -f "$DIR/settings.local.lua" ]; then
    cat > "$DIR/settings.local.lua" <<EOF
-- Your settings. Available names are at the top of dictee.lua (DEFAULTS).
-- After editing: Hammerspoon menu > Reload Config.
return {
  LANGUAGE = "$LANG_CODE",       -- transcription language (also in the 🎙 menu > Language)
  LIVE = $LIVE_DEFAULT,          -- live text while dictating
  -- PREFERRED_MIC = "Jabra",  -- force a specific microphone
  -- AUTO_SEND = false,        -- paste without sending
}
EOF
  fi
  if [ ! -f "$DIR/vocab.local.txt" ]; then
    cat > "$DIR/vocab.local.txt" <<'EOF'
# Words the dictation should spell right: names, jargon…
# Write them as sentences or comma-separated. Used from the next dictation on.
EOF
  fi

  # 6. Hook into Hammerspoon ------------------------------------------------------
  mkdir -p "$HOME/.hammerspoon"
  local INIT="$HOME/.hammerspoon/init.lua" LINE="dofile(\"$DIR/dictee.lua\")"
  touch "$INIT"
  # Remove any hook to another copy (otherwise two instances would run at once).
  grep -v 'dictee\.lua")' "$INIT" > "$INIT.tmp" || true
  echo "$LINE" >> "$INIT.tmp"
  mv "$INIT.tmp" "$INIT"

  # 7. Model test -----------------------------------------------------------------
  say "Testing transcription"
  "$PREFIX/bin/sox" -n -r 16000 -c 1 -b 16 "$DIR/tmp/test.wav" trim 0 1
  "$WHISPER" -m "$MODEL" -f "$DIR/tmp/test.wav" -l fr -nt -np >/dev/null 2>&1 \
    && echo "  OK" || fail "The model does not load. Delete $MODEL and run again."

  # 8. Start ----------------------------------------------------------------------
  pkill -x Hammerspoon 2>/dev/null && sleep 1 || true
  open -a Hammerspoon
  open "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility" 2>/dev/null || true

  cat <<MSG

$(printf '\033[1m')Murmur is installed.$(printf '\033[0m')

One-time steps left:
  1. System Settings > Privacy & Security > Accessibility:
     turn on "Hammerspoon" (the window just opened).
  2. On your first dictation, allow microphone access for Hammerspoon.
  3. If asked, allow notifications too.

Usage: press ⌘D and keep ⌘ held while speaking, release ⌘ to send.
Esc cancels. The 🎙 menu at the top of the screen keeps your recent dictations.
Updates install automatically.
MSG
}

main "$@"
