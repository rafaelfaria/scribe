# Scribe

Private, on-device dictation for macOS. Hold a shortcut, speak, and Scribe types the text into whatever app you're using.

- Local speech engines: Parakeet (with live preview and custom vocabulary), Whisper, SenseVoice, Apple Speech, or any OpenAI-compatible server
- Optional cleanup by a built-in local language model (Qwen 2.5 1.5B via llama.cpp), Apple Intelligence, or a server
- Dictionary of words, corrections, snippets and spoken commands; per-app styles; history with audio playback

Requires macOS 26.

## Build

```bash
./build.sh --run
```

Signed release with notarization: `scripts/release.sh` (needs a `scribe-notary` notarytool keychain profile).

Third-party licences are listed in `Resources/Credits.html` (regenerate with `scripts/gen-credits.py`).
