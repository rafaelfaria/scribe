#!/usr/bin/env python3
"""Writes Resources/Credits.html: the third-party notices Scribe must ship.

Covers every Swift package resolved in Package.resolved (read from
.build/checkouts) plus the Whisper model files downloaded at runtime.
macOS shows Credits.html in the standard About panel.
Run after changing dependencies: python3 scripts/gen-credits.py
"""
import html
import json
import pathlib

root = pathlib.Path(__file__).resolve().parent.parent
checkouts = root / ".build" / "checkouts"
pins = json.loads((root / "Package.resolved").read_text())["pins"]

# Swift packages that are resolved but never linked into the app binary.
# Leave empty unless a package is verifiably unused; over-crediting is harmless.
SKIP: set[str] = set()

# Model files are fetched at first launch, not compiled in, but they are
# still redistributed to users, so their notices ship too.
MODELS = [
    ("Whisper large-v3-turbo (model architecture and weights)", "OpenAI", "MIT",
     "https://github.com/openai/whisper",
     "MIT License\n\nCopyright (c) 2022 OpenAI\n\n" + "{MIT}"),
    ("WhisperKit Core ML model conversions", "Argmax, Inc.", "MIT",
     "https://huggingface.co/argmaxinc/whisperkit-coreml",
     "MIT License\n\nCopyright (c) 2024 argmax, inc.\n\n" + "{MIT}"),
    ("Parakeet TDT models (Ultra, Bark 3.0 Clean, TDT-CTC 110M), Core ML conversions", "NVIDIA; moondream; Conway Research; FluidInference",
     "CC-BY-4.0", "https://huggingface.co/FluidInference",
     "Licensed under the Creative Commons Attribution 4.0 International License. "
     "https://creativecommons.org/licenses/by/4.0/ — Models derived from NVIDIA Parakeet TDT 0.6B v3, "
     "post-trained by moondream (Ultra) and Conway Research (Bark 3.0 Clean); Core ML conversions by FluidInference."),
    ("Parakeet Realtime EOU 120M (live preview)", "NVIDIA; Core ML conversion by FluidInference", "NVIDIA Open Model License",
     "https://huggingface.co/FluidInference/parakeet-realtime-eou-120m-coreml",
     "Licensed by NVIDIA Corporation under the NVIDIA Open Model License. "
     "https://www.nvidia.com/en-us/agreements/enterprise-software/nvidia-open-model-license/"),
    ("SenseVoice Small", "FunAudioLLM (Alibaba); Core ML conversion by FluidInference", "FunASR Model License",
     "https://github.com/FunAudioLLM/SenseVoice",
     "Used under the FunASR Model License. https://github.com/modelscope/FunASR/blob/main/MODEL_LICENSE"),
    ("Qwen2.5-1.5B-Instruct (built-in AI model, GGUF)", "Alibaba Cloud (Qwen team)", "Apache-2.0",
     "https://huggingface.co/Qwen/Qwen2.5-1.5B-Instruct-GGUF",
     "Licensed under the Apache License, Version 2.0. http://www.apache.org/licenses/LICENSE-2.0"),
    ("llama.cpp (framework b12939)", "The ggml authors", "MIT", "https://github.com/ggml-org/llama.cpp",
     "MIT License\n\nCopyright (c) 2023-2026 The ggml authors\n\n" + "{MIT}"),
    ("Whisper tokenizer files (openai/whisper-large-v3)", "OpenAI", "Apache-2.0",
     "https://huggingface.co/openai/whisper-large-v3",
     "Licensed under the Apache License, Version 2.0. See the Apache License text "
     "included with the Swift packages below, or http://www.apache.org/licenses/LICENSE-2.0"),
]

MIT_BODY = """Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE."""


def license_files(directory: pathlib.Path) -> list[pathlib.Path]:
    names = ("LICENSE", "LICENSE.txt", "LICENSE.md", "NOTICE", "NOTICE.txt")
    return [directory / n for n in names if (directory / n).is_file()]


sections = []
for name, owner, kind, url, text in MODELS:
    sections.append((name, f"{owner} · {kind}", url, text.replace("{MIT}", MIT_BODY)))

for pin in sorted(pins, key=lambda p: p["identity"]):
    ident = pin["identity"]
    if ident in SKIP:
        continue
    directory = next((d for d in checkouts.iterdir() if d.name.lower() == ident.lower()), None)
    files = license_files(directory) if directory else []
    if not files:
        raise SystemExit(f"No licence file found for {ident}; add it by hand before shipping.")
    version = pin["state"].get("version") or pin["state"].get("revision", "")[:7]
    body = "\n\n".join(f.read_text(errors="replace").strip() for f in files)
    sections.append((ident, f"version {version}", pin["location"], body))

parts = [
    "<!DOCTYPE html><html><head><meta charset='utf-8'><style>",
    "body{font:11px -apple-system,sans-serif;color:#444}h3{font-size:12px;margin:14px 0 2px;color:#111}",
    ".meta{color:#888}pre{white-space:pre-wrap;font:10px ui-monospace,monospace;color:#555}",
    "</style></head><body>",
    "<p>Scribe is built with the following open-source software and models.</p>",
]
for title, meta, url, body in sections:
    parts.append(
        f"<h3>{html.escape(title)}</h3><div class='meta'>{html.escape(meta)} · "
        f"<a href='{html.escape(url)}'>{html.escape(url)}</a></div>"
        f"<details><summary>License</summary><pre>{html.escape(body)}</pre></details>"
    )
parts.append("</body></html>")

out = root / "Resources" / "Credits.html"
out.write_text("\n".join(parts))
print(f"Wrote {out.relative_to(root)} ({len(sections)} components)")
