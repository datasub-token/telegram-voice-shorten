# Shorter Voice Messages for Telegram iOS

Send a voice message without the "um"s. Once you stop recording, a Shorten button sits next to Enhance over the words of your voice. Tap it and the filler words, the repeats and the long pauses are cut out of the recording itself: the words that go are marked in the text and dissolve, and the voice message gets shorter, in the demo from 2:47 to 1:04. It is still sent as a voice message, in your own voice.

[![A voice draft of 2:47 with its words written out over the input field, filler words marked, and Shorten next to Enhance](Media/preview.png)](Media/demo.mp4)

▶︎ [Media/demo.mp4](Media/demo.mp4) — the concept, animated (19 s).

## Why

Voice messages are quick to record and slow to listen to. A good part of a long one is "um", "you know", words said twice and pauses to think, and the person listening sits through all of it, or plays it at 2× and loses the voice.

Telegram already writes a locked recording out as you speak, and Enhance cleans the text up with AI, but that only helps if you send text instead of the voice. Shorten keeps the voice and takes the padding out of it: the listener gets the same message, in the sender's own voice, in less time.

## What it does

- **Shorten next to Enhance.** When a recording is stopped and waits as a voice draft, its words stay over the input field with Enhance above them. Shorten comes in next to Enhance, a glass capsule with scissors, once the recognizer has written its last word. It is offered for a voice of 8 s or more whose words have their times.
- **While it works.** Its title turns to "Shortening…" and pulses, and the dictation light comes back round the field with its sheens, as while Enhance rewrites text.
- **What goes.** The AI's "voice" tone (the one Enhance uses without a style) cleans up the words. The words it dropped are cut from the voice, the words it rewrote stay, since the voice says what it says. Long pauses become natural ones, and the silence before the first word and after the last is trimmed.
- **The cut you can see.** The words that go are selected in the text, the way the trim handles select the words they cut off. A moment later they lift off and dissolve, the rest closes up, and the draft's waveform and length change to the shorter voice's.
- **Still a voice message.** The draft is the new recording: play it, trim it and send it as usual.

## How it works

| Piece | Where |
| --- | --- |
| What to cut: the AI's text lined up with the words, the rules, the pauses | `ChatInputDictationShorten.swift` (new) |
| The cut voice: decoded, cut with fades, encoded again, its waveform | `ChatInputDictationShorten.swift` (new) |
| The Shorten button | `ChatInputDictationShortenButton.swift` (new) |
| Shorten in Enhance's row, its working state with the dictation light | `ChatInputDictationLiveCard.swift` |
| The tap: the AI request, the cut, the words going, the new draft | `ChatTextInputPanelDictationShorten.swift` (new) |
| When it is offered, the hooks into the live transcript | `ChatTextInputPanelDictationLive.swift`, `ChatTextInputPanelDictation.swift` |
| The recorder of the old voice let go | `ChatControllerLoadDisplayNode.swift` |

- **Words have times.** The live transcript already carries where each word starts and ends in the recording (`DictationTranscript.Segment`): the trim handles use it to cut words off. Shorten works on the same times.
- **What the AI dropped.** The transcript's words and the AI's are lined up by their longest common subsequence, compared lower-cased, letters and digits only. Between two shared words, transcript words with no counterpart are cut only when the AI put nothing in their place; where it put something, it rewrote them, and they stay. A dropped run of more than five words is what was said, not a filler, and stays. If the AI dropped more than 40 % of the words, it summed the voice up rather than cleaned it, and the rules decide instead.
- **The rules.** Without AI (not on for the account, or the request failed): "um", "uh", "er", "hmm", "you know", "I mean", "э", "ну", "типа", "короче", "как бы", "в общем" and the like, and a word or a pair of words said twice in a row.
- **The pauses.** Where words went, the words on either side are joined with a 0.14 s gap: 0.24 s at a comma, 0.36 s at the end of a sentence, read from the transcript's punctuation. A pause longer than 0.7 s becomes 0.36 s. At least 0.06 s stays on either side of a word kept, since recognizers place a word's edges only roughly, and 0.15 s stays before the first word, 0.25 s after the last. Shorten does nothing when it would save less than 0.8 s.
- **The audio.** The draft's Ogg Opus file is decoded with `OggOpusReader` (48 kHz, mono), the pieces kept are joined with 8 ms fades so that no cut clicks, and the result is encoded again with `TGOggOpusWriter` in 20 ms frames, as `ManagedAudioRecorder` writes a recording. The waveform is made the recorder's way: 100 bars, scaled against 1.8 times their average. All of it runs off the main queue.
- **The new draft.** The voice is stored as a new `LocalFileMediaResource` and put in with the chat's own `replaceVoiceDraft`, without a trim. Then the transcript becomes the new voice's: the words kept, at their times in it, so that the trim handles still follow the words. `replaceVoiceDraft` now also lets go of the paused recorder when the draft's resource changes, since that recorder still holds the voice as it was recorded.

## Repository

| Path | What |
| --- | --- |
| `changes.patch` | The whole feature as one patch for Telegram-iOS: 10 files, +919 −16 |
| `Sources/` | The new files from the patch, for reading |
| `Media/demo.mp4` | The concept, animated |

## Changes

| File | Change |
| --- | --- |
| `submodules/TelegramUI/Components/Chat/ChatInputDictation/Sources/ChatInputDictationShorten.swift` | New: what to cut, the cut voice and its waveform |
| `submodules/TelegramUI/Components/Chat/ChatInputDictation/Sources/ChatInputDictationShortenButton.swift` | New: the Shorten button |
| `submodules/TelegramUI/Components/Chat/ChatInputDictation/Sources/ChatInputDictationLiveCard.swift` | Shorten in Enhance's row, its working state with the dictation light, VoiceOver |
| `submodules/TelegramUI/Components/Chat/ChatInputDictation/BUILD` | `OpusBinding` and `AudioWaveform` |
| `submodules/TelegramUI/Components/Chat/ChatTextInputPanelNode/Sources/ChatTextInputPanelDictationShorten.swift` | New: the tap, the cut, the new draft |
| `submodules/TelegramUI/Components/Chat/ChatTextInputPanelNode/Sources/ChatTextInputPanelDictationLive.swift` | Shorten offered once every word is in; the words cut go as the trim handles' do |
| `submodules/TelegramUI/Components/Chat/ChatTextInputPanelNode/Sources/ChatTextInputPanelDictation.swift` | Shorten's state on the live transcript |
| `submodules/TelegramUI/Components/Chat/ChatTextInputPanelNode/BUILD` | `AudioWaveform` |
| `submodules/TelegramUI/Sources/Chat/ChatControllerLoadDisplayNode.swift` | A new voice draft lets go of the old voice's recorder |
| `Telegram/Telegram-iOS/en.lproj/Localizable.strings` | The new strings |

## Trying it

This is a change to the Telegram-iOS source tree, not a standalone app. Apply the patch to a checkout of [TelegramMessenger/Telegram-iOS](https://github.com/TelegramMessenger/Telegram-iOS) (made against `master` at `4334a025cf`, 30 Nov 2026) and build the app as usual:

```sh
git apply changes.patch
```

Open a chat, lock a voice recording so that its words are written out over the input field as you speak, say something with a few "um"s for 8 seconds or more and stop. Over the words, tap Shorten.

## Limitations

- **The code has not been compiled.** It was written against the source and checked by reading, but it has not been built or run; expect small fixes before it compiles.
- **What goes depends on the AI's text.** Shorten asks the server for Enhance's "voice" cleanup and cuts the words it dropped. A real version would want a request that says which words to cut. Without AI the rules know English and Russian fillers only.
- **Word times are the recognizer's.** A word it places a little off loses an edge or keeps a breath; the margins and the fades soften that but do not fix it.
- **No undo.** The shorter voice takes the draft's place; the voice as recorded is not kept.
- **Once, and the recording does not go on.** After a cut, Shorten and record more leave: a recording that went on would be heard again from its start, the words cut included. Picking another language after a cut writes out the voice as it was recorded.
- **The waveform changes at once.** The draft's new waveform is not animated from the old one.
- **The button's scissors** are the system symbol, not a Telegram icon.
- **The demo is a concept render.** The screens are rebuilt from the app's source in an animation engine, and the chat and the voice are made up. In the video the words that go turn blue and Shorten stays after the cut; the code selects them as the trim handles do, and Shorten leaves. 2:47 to 1:04 is the demo's; a real saving depends on how one speaks.

## License

Telegram-iOS is distributed under the GNU General Public License v2.0, and so is this patch. See [LICENSE](LICENSE).
