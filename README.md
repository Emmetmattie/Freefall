# Freefall

An AI that uses your Mac for you. It lives in the notch: say "Jarvis", ask for something, and it clicks, types, runs commands and works with your files. You bring your own API key.

**It can make mistakes, and it has real control of your Mac.** Start on the Balanced security level. Press Esc twice to stop it.

## Build

Needs macOS 14 or later and Xcode's command line tools. No other dependencies.

```sh
./build.sh          # build/Freefall.app
./build.sh share    # build/share/Freefall.zip, to give to someone
swift test
```

Open the app and follow the welcome page: API key, permissions, security level, and (optional) teaching it your voice.

## What it does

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

At every level, if OpenAI flags a step as a possible trick, Freefall stops and asks. See [SECURITY.md](SECURITY.md) for what this does and doesn't protect against.

## Privacy

Freefall has no server and no analytics. Screenshots, requests and the files it reads go to the AI provider you choose; voice chats go to OpenAI. Wake-word audio and your voiceprint stay on the Mac. Keys are in the Keychain. Things you ask it to remember are kept in a file on the Mac and sent to the AI with each request.

## Credits

Voice recognition uses a [Core ML build](https://huggingface.co/FluidInference/speaker-diarization-coreml) of WeSpeaker, downloaded from Hugging Face on request and checked against a pinned checksum. It isn't part of this repository and has its own licence.

Not affiliated with OpenAI, Autodesk, Bambu Lab or Marvel.

[MIT licence](LICENSE)
