<p align="center">
  <img src="Resources/AppIcon-1024.png" alt="" width="92" />
</p>

<h1 align="center">Lowkey</h1>

<p align="center">
  Hold <strong>Right Command</strong>, speak, then release to insert your words.<br />
  Lowkey transcribes on your Mac without an account or a cloud speech service.
</p>

<p align="center">
  <a href="#quick-start">Quick start</a> ·
  <a href="#settings">Settings</a> ·
  <a href="#privacy-and-history">Privacy and history</a> ·
  <a href="#development">Development</a>
</p>

<p align="center">
  <img src="docs/images/window.png" alt="Lowkey History with searchable dictations and playback controls" width="680" />
</p>

> This guide and the screenshots describe the local **2.2.0 build 12**. The latest
> [published release, v2.1.0](https://github.com/nhwoodward/Lowkey/releases/tag/v2.1.0),
> can start Whisper automatically if Parakeet is unavailable. The local build waits
> for the engine you select. Its new clipboard and recording controls are described below.

## Quick start

Lowkey targets macOS 14 or later. We recommend 8 GB of memory or more. Apple
silicon supports Parakeet and Whisper. Intel Macs use Whisper. The installers
require [Homebrew](https://brew.sh) and the Xcode Command Line Tools.

### Install the published app

The [release installer](Scripts/install-release.sh) downloads the app for your
Mac, installs `whisper-server` if needed, and fetches its English model.
It installs Lowkey in `~/Applications` and opens it.

```sh
curl -fsSL https://raw.githubusercontent.com/nhwoodward/Lowkey/main/Scripts/install-release.sh | zsh
```

For a manual installation, choose `Lowkey-arm64.zip` for Apple silicon or
`Lowkey-x86_64.zip` for Intel from [Releases](https://github.com/nhwoodward/Lowkey/releases/latest).
The app archive alone does not install the Whisper server or its model.

### Install from this checkout

Use a Swift 6 toolchain. From the root of the checkout you want to install, run

```sh
./Scripts/install.sh
```

This builds and replaces `~/Applications/Lowkey.app`. For an isolated preview
that keeps the installed app in place, see [Development](#development).

### Dictate with the 2.2.0 preview

1. Allow **Microphone** for recording and **Accessibility** for the global shortcut and text insertion.
2. Wait for the selected model to be ready. The first download can take a few minutes.
3. Click in a text field. Hold **Right Command**, speak, then release. Keep the destination app in front until the text arrives.
4. To dictate hands-free, double-tap the shortcut. Press it again or click the bar to finish. Press **Esc** while recording to discard the take.

The bar counts down the last ten seconds of the two-minute limit. If insertion
fails, check the message on the bar. You can reopen **History** or choose
**Paste Last Dictation** from the menu bar.

## Settings

Open **Settings** from the menu bar or press **⌘,** in Lowkey. The sidebar
shows the selected engine and its status.

<p align="center">
  <img src="docs/images/settings.png" alt="General settings with startup, feedback and shortcut options" width="48%" />
  <img src="docs/images/settings-dictation.png" alt="Dictation settings with microphone, engine and clipboard options" width="48%" />
</p>

| Page | What you can change |
| --- | --- |
| General | Open at login, show Lowkey in the Dock, play sounds, keep the idle microphone visible or pause music while speaking. |
| Dictation | Choose a shortcut, microphone, engine, punctuation style and clipboard behavior. |
| Vocabulary | Correct spellings with **Replacements** or expand a spoken phrase with **Snippets**. |
| Privacy | Check permissions, review saved recordings, show the data folder in Finder or clear History. |

### Choose a speech engine

**Parakeet** is the default on Apple silicon. It recognizes English in the app
using Core ML and the Neural Engine. FluidAudio downloads its model on first use.

**Whisper** runs a local `whisper-server` on `127.0.0.1`. The installer
fetches the English-only `ggml-small.en-q5_1.bin` model. For **Auto detect** or
another language, select Whisper and choose a multilingual model. If you already
have `ggml-small-q5_1.bin`, `ggml-small.bin` or `ggml-base.bin` beside the
English model, Lowkey can select it automatically. **Model** shows the resolved filename.

When you switch engines, Lowkey finishes the current recording or transcription,
unloads the previous model and starts the selected one. Downloaded models stay
on disk. If loading fails, open **Dictation** to review the error and retry.

### Choose how text reaches your app

The **Copy to clipboard** setting controls automatic delivery. You can still
choose **Copy** in History at any time.

| Setting | Behavior |
| --- | --- |
| If paste is unconfirmed | The default. Lowkey uses the clipboard for a normal paste and restores the previous contents after confirming insertion. If the field cannot be read, the transcript may stay on the clipboard even when it appeared in the app. |
| Always | Lowkey tries to leave a copy of the transcript on the clipboard. |
| Never | Lowkey skips the clipboard and uses direct insertion in supported editable fields. If the app cannot accept direct insertion, retrieve the transcript from History. |

Lowkey checks that the destination app still has focus and avoids overwriting a
newer copy during delivery. In **WezTerm**, Lowkey uses the CLI directly. For a
live dictation it checks the captured pane and its connection again before
sending. If either changed or the command fails, Lowkey avoids a second paste.
Check the destination before retrying, since a timeout can occur after insertion.

## Privacy and history

Recognition runs locally. Model downloads require an internet connection.
Text you send to another app or copy to the system clipboard is subject to
that app’s and macOS’s sharing settings.

- **History** keeps up to 80 successful transcripts and their recordings. Search by text, double-click to read the full transcript or select a row and press **Space** to play its audio.
- **Import Audio** accepts up to two minutes of audio. Lowkey converts it in memory to 16 kHz mono PCM and saves its own WAV when transcription succeeds. Your original file stays in place.
- Cancelled takes and recognition failures produce no new recording file. A failed paste is different. The recognized text still goes to History.
- **Settings > Privacy** lists additional recordings left by earlier versions or interrupted saves. Upgrading leaves them in place. Review them with **Show in Finder** before confirming **Clear History**, which also removes those extra recordings.
- If History cannot be saved, copy the text you need before quitting. Lowkey keeps the new transcript available in memory and preserves the previous index if the write fails.
- If Lowkey cannot read your settings, it disables automatic clipboard copying and shows a warning in Settings. Saving a change backs up the damaged preferences before replacing them.

The installed app stores `config.json`, `history.json`, recordings, vocabulary,
snippets, Whisper models and logs under `~/Library/Application Support/Lowkey/`.
FluidAudio manages its own Parakeet model cache. Treat local logs, recordings
and screenshots as private when sharing diagnostics.

## Development

Use full Xcode for XCTest. The following commands run the suite with separate
test data and launch **Lowkey Development**.

```sh
LOWKEY_SUPPORT_DIRECTORY="$PWD/dist/test-support" swift test
./script/build_and_run.sh
```

The development app has its own bundle identifier and stores data in
`dist/development-support`. A fresh development profile uses **Right Option**
and port `18791`. Grant permissions to **Lowkey Development** separately when
testing live dictation. Existing speech models can be shared with the installed app.

For review, set `LOWKEY_UI` to `main`, `settings:Dictation`, `setup` or
`flow-audit`. Debug builds support `LOWKEY_SNAPSHOT_DIR` for timed window
captures and `LOWKEY_NO_PASTE=1` to suppress automatic insertion. Use synthetic
content for screenshots.

See the [interaction and release checklist](docs/verification-2026-09-05.md)
and the [engine switching checks](docs/engine-memory-verification-2026-09-07.md)
before releasing a build.

### Package and sign

To build a release archive for the current architecture without installing it, run

```sh
LOWKEY_VERSION=2.2.0 ./Scripts/package-release.sh
```

The [release workflow](.github/workflows/release.yml) packages Apple silicon
and Intel archives with SHA-256 checksums. Run it manually to build artifacts
for review. Pushing a `v*` tag triggers publication to GitHub Releases.

[Local installations](Scripts/bundle.sh) reuse the installed app’s signing identity.
New installations prefer Developer ID Application and otherwise use a self-signed `Lowkey Local` identity.
Changing the signing identity may require granting permissions again.

Release packaging uses ad hoc signing unless a signing identity is configured.
For Developer ID signing, configure the workflow secrets
`DEVELOPER_ID_CERTIFICATE_BASE64` and `DEVELOPER_ID_CERTIFICATE_PASSWORD`.
For notarization, also configure `LOWKEY_NOTARY_APPLE_ID`,
`LOWKEY_NOTARY_TEAM_ID` and `LOWKEY_NOTARY_PASSWORD`. Keep certificates and
credentials outside the repository.

## Credits and license

Lowkey uses [NVIDIA Parakeet TDT v2](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v2)
(CC BY 4.0) through [FluidAudio](https://github.com/FluidInference/FluidAudio)
and [OpenAI Whisper](https://github.com/openai/whisper) through
[whisper.cpp](https://github.com/ggml-org/whisper.cpp). Lowkey is an independent
project with no affiliation to those organizations.

Lowkey is available under the [MIT License](LICENSE).
