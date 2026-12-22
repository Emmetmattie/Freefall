# Midair

*Formerly called Freefall. It was renamed because another project already used that name.*

An AI that uses your computer for you. On a Mac it lives in the notch: say "Jarvis", ask for something, and it clicks, types, runs commands and works with your files. You bring your own API key.

**It can make mistakes, and it has real control of your computer.** Start on the Balanced security level. Press Esc twice to stop it.

## Download

- **Mac** (macOS 14 or later): [Midair.zip](https://github.com/Emmetmattie/Midair/releases/latest/download/Midair.zip)
- **Windows** (10 or 11, 64-bit, beta): [Midair-Windows-Setup.exe](https://github.com/Emmetmattie/Midair/releases/latest/download/Midair-Windows-Setup.exe)
- **Linux** (64-bit, beta): [Midair-Linux.deb](https://github.com/Emmetmattie/Midair/releases/latest/download/Midair-Linux.deb) for Ubuntu, Debian and Mint, or [Midair-Linux.AppImage](https://github.com/Emmetmattie/Midair/releases/latest/download/Midair-Linux.AppImage) for others

None of these are signed with a paid certificate, so your system warns you the first time. On Windows, choose More info, then Run anyway.

## Windows and Linux

A separate, smaller app in [`desktop/`](desktop), for OpenAI keys only. It has typing and voice chat, screen control, drawing, files, commands, web search, memory and the four security levels. Open it with Ctrl+Alt+Space.

To talk, say "Jarvis", wiggle the pointer at the top middle of the screen, or press Ctrl+Alt+J. A little face drops down while you chat; push the pointer up into it to stop. "Jarvis" is optional and is recognized on your computer. It answers anyone who says it, and words that sound close, like "Java is", can set it off.

It doesn't have the voice lock, texting, MCP servers, other AI providers, printing, Fusion or self-editing.

On Linux, seeing and controlling the screen, and the wiggle, need an X11 session: Wayland doesn't allow it, though everything else works there. Drawing also needs a desktop with transparency.

To build it, with Node 22 or later: `cd desktop && npm install && node wake/fetch.js && npm run dist`.

## Build for Mac

Needs macOS 14 or later and Xcode's command line tools. No other dependencies.

```sh
./build.sh          # build/Midair.app
./build.sh share    # build/share/Midair.zip, to give to someone
swift test
```

Open the app and follow the welcome page: API key, permissions, security level, and (optional) teaching it your voice.

## What it does on a Mac

- Sees the screen, clicks and types (best with OpenAI's computer-use models; Gemini, Groq, OpenRouter and Ollama also work, less precisely)
- Live voice chat, through OpenAI
- "Jarvis" wake word, recognized on the Mac
- Answers only your voice, if you teach it
- Files, terminal commands and web search
- Draws on the screen to show you where to click, and puts text answers on screen
- Remembers what you ask it to
- Any MCP server
- iMessage: text yourself "Jarvis, …"
- Slices and prints on Bambu Lab printers, and designs in Autodesk Fusion
- Edits and rebuilds its own source

## Security levels

| | Full Access | Balanced (default) | Ask Every Time | Super Secure |
|---|---|---|---|---|
| Clicking and typing | free | free | asks | asks |
| Reading ordinary files | free | free | free | asks |
| Reading private files and keys | free | asks | asks | asks |
| Changing files | free | asks | asks | asks |
| Commands, Fusion scripts | free | asks | asks | off |
| Connected services | free | asks, except read-only | asks | off |
| Rebuilding itself | free | asks | asks | off |
| Texting, web search | on | on | on | off |
| Screen shared in voice chats | on | on | on | off |

At every level, if OpenAI flags a step as a possible trick, Midair stops and asks. See [SECURITY.md](SECURITY.md) for what this does and doesn't protect against.

## Privacy

Midair has no server and no analytics. Screenshots, requests and the files it reads go to the AI provider you choose; voice chats go to OpenAI. Wake-word audio and your voiceprint stay on the Mac. Keys are in the Keychain. Things you ask it to remember are kept in a file on the Mac and sent to the AI with each request.

## Credits

Voice recognition uses a [Core ML build](https://huggingface.co/FluidInference/speaker-diarization-coreml) of WeSpeaker, downloaded from Hugging Face on request and checked against a pinned checksum. It isn't part of this repository and has its own licence.

On Windows and Linux, "Jarvis" is recognized with [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx) and its GigaSpeech keyword model, both under the Apache License 2.0. They come with the app.

Not affiliated with OpenAI, Autodesk, Bambu Lab or Marvel.

[MIT licence](LICENSE)
