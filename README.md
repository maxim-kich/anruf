# Anruf

<img src="docs/live.png" width="260" alt="A call: your words appear live"> <img src="docs/talk.png" width="260" alt="Corrections in your own sentence"> <img src="docs/review.png" width="260" alt="The review after a call">

A Mac menu-bar app that phones you so you practise speaking German. Karl, the caller, knows a bit about your life, corrects your mistakes and writes a short review after each call.

- **Corrections:** the wrong words are marked in your own sentence, with the right form and the rule below it.
- **Appointments:** set them in the app, or ask Karl during a call ("Ruf mich morgen um 18 Uhr an").
- **Surprise calls:** at random times inside your hours. They wait while your mic is in use, the screen is locked or you are away.
- **Memory:** what you write about yourself (interests, everyday life, what you need German for), facts from earlier calls, and ChatGPT data you import yourself. All visible and editable in the app.
- **A real Mac app:** SwiftUI and Liquid Glass, light and dark. A call rings as a small banner in the top right corner of the screen you are on, and opens into a compact window when you answer.
- **Live text:** your words appear while you are still speaking.
- **Speech stays on this Mac** and is never written to disk. Text goes to OpenAI through your own ChatGPT plan, with OpenAI's [Sign in with ChatGPT for open-source apps](https://learn.chatgpt.com/siwc/token-sharing-open-source). The sign-in is kept in one file on this Mac that only you can read.

## Use it

**[Download the latest version](https://github.com/maxim-kich/anruf/releases/latest)**, unpack it and move Anruf to your Applications folder. It is signed and checked by Apple.

Needs macOS 26+, Apple silicon and a ChatGPT plan that can be used in other apps (OpenAI decides which). Open the app: it downloads its engines (about 190 MB, every file checked), then helps you connect ChatGPT. Everything goes to `~/Library/Application Support/Anruf`.

## Build it

    ./setup.sh && open dist/Anruf.app

Needs Xcode command line tools and Rust (`brew install rust`). `./share.sh` makes a signed copy for other people.

## Tests

    PY="$HOME/Library/Application Support/Anruf/venv/bin/python"
    "$PY" tests/test_logic.py      # rules, instant
    "$PY" tests/test_openai.py     # sign-in, renewal, errors, against a stand-in for OpenAI
    tests/first_start.sh           # empty Mac: downloads everything into a throwaway folder
    swiftc app/Model.swift tests/marks.swift -parse-as-library -o "$TMPDIR/marks" && "$TMPDIR/marks"  # which words get marked
    "$PY" tests/models.py out.json gpt-6.1-terra gpt-6.2-sol   # compares GPT models in Karl's job, uses your plan
    "$PY" tests/mistakes.py        # does the recogniser keep learner mistakes?
    tests/screens.sh /tmp/shots    # every screen as PNG, light and dark, invisible, made-up data
    tests/mic_path.sh "Ich habe gegangen zu der Arzt."   # full call with live text through a fake mic, invisible
    "$PY" tests/live_call.py       # full call without the app window; --real uses your ChatGPT sign-in

## Parts and licences

Anruf is free software under the [GNU General Public License v3.0](LICENSE). It uses:

TinyASR and its German model (Apache-2.0), Silero VAD (MIT), Piper (GPL-3.0), Thorsten voice (CC0). Icons: SF Symbols (Apple). Karl's portrait was made with OpenAI's image generation. The GPT models are not open source. ChatGPT and its logo belong to OpenAI; Anruf is an independent project and not made or endorsed by OpenAI.
