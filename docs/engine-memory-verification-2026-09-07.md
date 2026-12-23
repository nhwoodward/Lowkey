# Speech engine switching and memory

The September 7, 2026 review investigated automatic fallback in the published
2.1.0 app. After a short Parakeet recording failed, a Whisper process could
remain resident during later Parakeet dictations. A single observation placed
that process at about 300 MiB of physical memory. That measurement applies to
the extra process in that run only.

The current source loads one selected engine at a time. These checks describe
how to assess that behavior on a new build.

## Switch engines

Use the [development app](../README.md#development) on Apple silicon with a
short spoken fixture, a 250 ms WAV, a local Whisper model and its server.
Record the build number, hardware, selected language and model, and whether
model files were cached before the run.

1. Select **Parakeet** with **English** and wait for **Ready**. Confirm that the development app has no Whisper child process. Import the spoken fixture and compare the transcript with the expected phrase.
2. Import the 250 ms clip. It should yield no text and leave Whisper stopped. A short clip exercises the duration check. Test a real model error separately.
3. Select **Whisper** and watch the app log. Parakeet should unload before the new server starts. Confirm that the server belongs to the development app and that the spoken fixture transcribes.
4. Enable **Auto detect** or choose another language with a multilingual Whisper model. Check that **Settings > Dictation** shows the effective filename. Try an English-only model with no compatible sibling and verify the guidance.
5. Switch back to **Parakeet**. Confirm that the owned Whisper process exits before Parakeet becomes ready. Repeat the original import.
6. Change engines while recording and while transcribing. The active take should finish with its original configuration. Switch several times during loading and check that only the final selection becomes ready.
7. Exercise an unavailable model or server and the **Retry** action. Check that a failure does not silently activate the other recognizer. Confirm that quitting stops any server the app started.

## Measure comparable workloads

Use Activity Monitor or `vmmap -summary` on the development app and its own
Whisper process. Compare physical footprint after startup, after the same
sequence of recordings and after each engine switch. Keep idle time, model,
clip length and system load comparable. Separate cold downloads, model loading
and recognition time. Reserved virtual address space does not measure physical
memory use.

## Checks requiring a live environment

Repeat on Intel using Whisper and verify the handling of a saved Parakeet
preference. Check an actual Core ML failure on Apple silicon when feasible.
An import alone cannot establish physical microphone capture or cross-app
delivery. Use the [interaction checklist](verification-2026-09-05.md) for those paths.
