# Dictation and release checklist

The September 5, 2026 review covered an earlier build on Apple silicon.
This checklist carries forward the methods and unresolved cases for the next
release. Record results separately for each build, architecture and macOS version.

## Start with isolated data

Use the [development app](../README.md#development) and a test profile with
synthetic audio, disposable text documents and a known clipboard value. Check
the app name and bundle identifier before changing permissions or clearing
history. Keep private recordings, full logs and screenshots out of public reports.

Run the automated suite and a release build from the checkout.

```sh
LOWKEY_SUPPORT_DIRECTORY="$PWD/dist/test-support" swift test
swift build -c release --product Lowkey
```

## Exercise the app

| Check | What to verify |
| --- | --- |
| First launch | Try denied and granted Microphone and Accessibility permissions. Return from System Settings and check that setup and the menu reflect the new state. |
| Shortcut | Hold and release the assigned key, double-tap for hands-free, finish with the bar and cancel with Esc. Try a normal shortcut chord and a Command-click. Cancelled takes should leave no History entry or recording. |
| Microphone | Speak into the selected microphone. Disconnect it and confirm that a missing device is reported. Compare a live take with an import of the same phrase to separate capture issues from recognition errors. |
| Delivery | Start in TextEdit and then test a local browser field. Inspect the actual field after insertion. Count duplicate insertions and compare the clipboard before and after each mode. |
| Clipboard | Exercise **Always**, **If paste is unconfirmed** and **Never**. Include an empty clipboard and a multi-format item. In **Never**, check that the pasteboard change count stays unchanged throughout automatic delivery. Test copying another item while Lowkey is working. |
| Destination changes | Switch apps during recording, during recognition and just before insertion. Check both documents for unintended text. Try changing WezTerm panes and reconnecting the terminal between capture and delivery. |
| Imports | Import a short 44.1 kHz stereo recording through **Import Audio**. Compare the original file’s checksum before import, after transcription and after deleting the History entry. Repeat with an unsupported file and one longer than two minutes. |
| History | Play, copy, search and delete entries. Verify the 80-entry limit after a restart. In a disposable profile, check that older unindexed recordings survive launch and are counted before an explicit **Clear History**. |
| Interface | Exercise setup, History, transcript detail and all four Settings pages in both appearances. Check keyboard navigation, long messages, focus, reduced motion and the transition from waveform to completion. Confirm that the bar stays on screen. |

For engine selection, language and memory, follow the [engine checklist](engine-memory-verification-2026-09-07.md).

### Visual review

A debug build can preview bar states with `LOWKEY_UI=flow-audit`.
Inspect the listening waveform, countdown, processing indicator, checkmark,
short messages and long errors. Check for clipped text and lingering animation
after rapid cancellation. Preview states do not exercise actual microphone,
permission or paste failures.

If Accessibility appears enabled but the development app reports otherwise,
check the signature of the exact bundle that launched. A rebuilt app signed
with a different identity may require a fresh permission grant.

## Open acceptance checks

Two Apple Terminal attempts in the earlier review reported failure without a
confirmed visible result. Retest with a disposable destination and harmless
text. Verify the actual destination before retrying.

The next release still needs physical global Escape, microphone-to-paste
timing and focus changes during recognition and keystroke delivery. Repeat the
key paths on supported older macOS versions and on Intel hardware. A past
successful TextEdit or WezTerm run only covers that earlier build.

Before distribution, verify both CPU archives, version and build numbers,
checksums, signatures and any required notarization. Test a fresh download
and an upgrade separately. Use a disposable profile to verify that the upgrade
preserves existing preferences, vocabulary and History.
