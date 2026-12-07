# Murmur

*Local hold-to-dictate for macOS, powered by whisper.cpp.*

Press ⌘D, talk, release ⌘: your words are pasted into whatever text field you're in (Claude, Messages, Mail, Notes, Terminal…) and sent. Everything runs on your Mac and no audio ever leaves it. No account and no API key needed.

- **Live preview**: a small bubble above the text field shows what you're saying as you speak.
- **Nothing gets lost**: every dictation (text and audio) is kept in a local history. If a transcription fails or stalls, it finishes in the background and lands on your clipboard.
- **Any language**: English by default, plus French, Spanish, German, Italian, Portuguese, Dutch or auto-detect, one click away.
- **Auto-updates**: new versions install themselves between two dictations.

Requires macOS on Apple silicon (M1 or later) for the best experience. Intel Macs get a lighter model without the live preview.

## Install

Open **Terminal**, paste this line and press Return:

```bash
curl -fsSL https://raw.githubusercontent.com/jbmarchetti/murmur/main/install.sh | bash
```

Plan on about 5 minutes, mostly for the transcription model download (550 MB). If Homebrew isn't installed yet, your Mac password will be asked once. The installer sets up [Homebrew](https://brew.sh), [whisper.cpp](https://github.com/ggml-org/whisper.cpp), [SoX](https://sox.sourceforge.net) and [Hammerspoon](https://www.hammerspoon.org), downloads the model and picks your Mac's language as the transcription language.

Then, once:

1. **System Settings → Privacy & Security → Accessibility**: turn on **Hammerspoon**. The window opens by itself at the end of the install.
2. On your first dictation, **allow microphone access** for Hammerspoon.
3. If macOS asks, **allow notifications** for Hammerspoon. They tell you when a dictation was recovered or Murmur was updated.

Re-running the install command is safe: it repairs what's missing and never touches your settings, vocabulary or history.

## Use

1. Click into the field you want to type in.
2. Press **⌘D** and **keep ⌘ held** while you speak. You can let go of D.
3. **Release ⌘**: the text is pasted and sent.

**Esc** cancels.

## The 🎙 menu

- **Recent dictations**: click one to copy it.
- **Language**: switch the transcription language. Murmur reloads by itself.
- **Edit my vocabulary…**: add names and jargon the transcription gets wrong (`vocab.local.txt`).
- **Edit my settings…**: e.g. paste without sending (`AUTO_SEND = false`) or force a microphone (`PREFERRED_MIC = "Jabra"`). All settings are listed at the top of [`dictee.lua`](dictee.lua). After editing, choose **Reload Config** in the Hammerspoon menu.
- **Open history folder**: text is kept forever (`historique/journal.txt`), audio for 7 days.
- **Update now**.

Your settings, vocabulary and history live next to the code (by default in `~/Murmur`), are ignored by git and are never overwritten by updates.

## Troubleshooting

- **Nothing happens on ⌘D**: check that Hammerspoon is enabled under Accessibility. If it is but still does nothing, remove it from the list with "−", relaunch Hammerspoon and enable it again. This happens after Hammerspoon updates.
- **"Nothing heard"**: check the input device in System Settings → Sound → Input, and Hammerspoon's microphone permission.
- **Bluetooth headsets** switch to a low-quality "call" mode when the mic is opened. Prefer USB or the built-in mic.
- **Anything else**: run the install command again. Logs are in the Hammerspoon console, on lines starting with `[murmur]`.

## How it works

Hammerspoon catches ⌘D and draws the bubble. SoX records the microphone continuously into a short local buffer: some microphones take over a second to start, which used to cut off the first words. While you speak, a local `whisper-server` (model kept in memory) transcribes the audio so far for the live preview. On release, a final pass transcribes the whole recording, and the text is pasted at once once ⌘ is up, so no letter can trigger a ⌘ shortcut.

## License

MIT
