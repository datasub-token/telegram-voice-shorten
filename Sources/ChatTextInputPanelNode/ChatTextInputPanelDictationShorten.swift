import Foundation
import UIKit
import Display
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import AccountContext
import ChatPresentationInterfaceState
import ChatInterfaceState
import ChatInputDictation
import AudioWaveform

/// Shorten is offered over a voice draft at least this long (seconds).
private let chatInputDictationShortenMinimumDuration: Double = 8.0

/// What came of a cut.
private enum ChatInputDictationShortenOutcome {
    case shortened(ChatInputDictationShortenPlan, ChatInputDictationShortenedVoice)
    /// The voice is to the point already: too little to cut.
    case nothingToCut
    /// The voice could not be read or written.
    case failed
}

/// Shorten, over a voice draft written out live (`ChatInputDictationLiveCard`): the voice itself is cut down to what is
/// said in it. The AI cleans the transcript up ("voice", Enhance's own tone without a style: filler words and repeats
/// go); the words it dropped and the long pauses are cut from the recording (`chatInputDictationShortenPlan`,
/// `chatInputDictationCutVoice`), and the draft becomes the shorter voice. The words that go are selected first, as the
/// trim handles select the words they cut off, then dissolve as the rest closes up, while the draft's waveform and length
/// change to the new voice's. It is still sent as a voice message.
extension ChatTextInputPanelDictation {
    /// Offered once per recording, over its voice draft, once the recognizer has written its last word (the cut follows
    /// the words' times), for a voice long enough for a cut to be worth it.
    func showLiveShortenIfNeeded(_ live: Live) {
        guard !live.didShowShorten, !live.didShorten, live.isRecordingOver, live.hasSeenDraft, live.session == nil, !live.transcript.segments.isEmpty, let duration = live.draftDuration, duration >= chatInputDictationShortenMinimumDuration else {
            return
        }
        live.didShowShorten = true
        live.card.setShortenShown(true, animated: live.card.window != nil)
    }

    /// The tap on Shorten: the light runs through the field and its words while the voice is cut.
    func shortenLive() {
        guard let live = self.live, live.isRecordingOver, live.session == nil, !live.isShortening, !live.didShorten, !live.isTrimming else {
            return
        }
        live.isShortening = true
        self.haptic.impact(.light)
        let lightStartTime = CACurrentMediaTime()
        live.card.setShortening(true, lightStartTime: lightStartTime)
        live.textEffect.startProcessingLight(text: live.text.string, location: 0, startTime: lightStartTime)
        self.runLiveShortening(live)
    }

    private func runLiveShortening(_ live: Live) {
        guard let panel = self.panel, let context = panel.context, self.live === live, case let .audio(draft)? = panel.presentationInterfaceState?.interfaceState.mediaDraftState, let path = context.engine.resources.completedResourcePath(id: EngineMediaResource.Id(draft.resource.id)) else {
            self.stopLiveShortening(live, outcome: .failed)
            return
        }
        let transcript = live.transcript
        let trimRange = live.trimRange
        let text = chatInputDictationKeptText(transcript, trimRange: trimRange)
        guard !text.isEmpty else {
            self.stopLiveShortening(live, outcome: .nothingToCut)
            return
        }
        // The AI's clean copy of the text shown; without AI, or when it fails, Shorten's own rules decide what goes.
        let cleaned: Signal<String?, NoError>
        if panel.isAIEnabled {
            cleaned = context.engine.messages.composeMessageWithAI(text: text, entities: [], changeStyle: .standard("voice"))
            |> map { text, _ -> String? in
                return text
            }
            |> `catch` { _ -> Signal<String?, NoError> in
                return .single(nil)
            }
        } else {
            cleaned = .single(nil)
        }
        let duration = draft.duration
        // Decoding the voice, cutting it and encoding it again takes a while: off the main queue.
        let outcome: Signal<ChatInputDictationShortenOutcome, NoError> = cleaned
        |> mapToSignal { cleanedText -> Signal<ChatInputDictationShortenOutcome, NoError> in
            return Signal { subscriber in
                let outcome: ChatInputDictationShortenOutcome
                if let plan = chatInputDictationShortenPlan(transcript: transcript, cleanedText: cleanedText, trimRange: trimRange, duration: duration) {
                    if let voice = chatInputDictationCutVoice(path: path, kept: plan.kept) {
                        outcome = .shortened(plan, voice)
                    } else {
                        outcome = .failed
                    }
                } else {
                    outcome = .nothingToCut
                }
                subscriber.putNext(outcome)
                subscriber.putCompletion()
                return EmptyDisposable
            }
            |> runOn(Queue.concurrentDefaultQueue())
        }
        live.shortenDisposable.set((outcome
        |> deliverOnMainQueue).startStrict(next: { [weak self, weak live] outcome in
            guard let self, let live, self.live === live else {
                return
            }
            guard case let .shortened(plan, voice) = outcome else {
                self.stopLiveShortening(live, outcome: outcome)
                return
            }
            // The voice or its words changed meanwhile (the trim handles moved, the draft went or was replaced): what was
            // cut is no longer what is there.
            guard live.transcript == transcript, live.trimRange == trimRange, !live.isTrimming, case let .audio(current)? = self.panel?.presentationInterfaceState?.interfaceState.mediaDraftState, current.resource.fileId == draft.resource.fileId else {
                self.stopLiveShortening(live, outcome: nil)
                return
            }
            self.applyLiveShortening(live, plan: plan, voice: voice)
        }))
    }

    /// The words that go are selected where they are; a moment later they lift off and dissolve as the rest closes up, and
    /// the draft becomes the shorter voice. Once the words have landed, the transcript is the new voice's.
    private func applyLiveShortening(_ live: Live, plan: ChatInputDictationShortenPlan, voice: ChatInputDictationShortenedVoice) {
        live.didShorten = true
        let transcript = live.transcript
        self.setLiveHighlights(live, segments: plan.removed)
        Queue.mainQueue().after(0.8, { [weak self, weak live] in
            guard let self, let live, self.live === live else {
                return
            }
            guard let panel = self.panel, let context = panel.context, let replaceVoiceDraft = panel.interfaceInteraction?.replaceVoiceDraft, live.transcript == transcript, !live.isTrimming else {
                live.didShorten = false
                self.setLiveHighlights(live, segments: [])
                self.stopLiveShortening(live, outcome: nil)
                return
            }
            let shown = chatInputDictationKeptSegments(transcript, trimRange: live.trimRange) ?? Set(0 ..< transcript.segments.count)
            let kept = shown.subtracting(plan.removed)
            self.deleteLiveWords(live, removed: plan.removed, keeping: kept)

            // The draft is the new voice from here: its waveform and its length change as the words go. A new resource,
            // so that the chat lets go of the recorder that still holds the voice as it was recorded (`replaceVoiceDraft`).
            let resource = LocalFileMediaResource(fileId: Int64.random(in: Int64.min ... Int64.max), size: Int64(voice.data.count))
            context.engine.resources.storeResourceData(id: EngineMediaResource.Id(resource.id), data: voice.data)
            let audio = ChatInterfaceMediaDraftState.Audio(
                resource: resource,
                fileSize: Int32(voice.data.count),
                duration: voice.duration,
                waveform: AudioWaveform(bitstream: voice.waveform, bitsPerSample: 5),
                trimRange: nil,
                resumeData: voice.resumeData
            )
            replaceVoiceDraft(.audio(audio), panel.inputTextState, .animated(duration: 0.4, curve: .spring))
            self.haptic.success()

            // The words that stay glide to their new places (`reflowLiveText`) and land.
            Queue.mainQueue().after(0.9, { [weak self, weak live] in
                guard let self, let live, self.live === live else {
                    return
                }
                // From here the words are the new voice's, at their times in it: its trim handles follow them.
                live.transcript = chatInputDictationShortenedTranscript(transcript, kept: kept, plan: plan)
                live.trimRange = nil
                live.hasTrimFromHandles = false
                live.trimReachedRecorder = true
                live.draftDuration = voice.duration
                self.showLiveText(live, crossfade: false)
                self.stopLiveShortening(live, outcome: nil)
                // Cut once: the voice is to the point now. The recording does not go on from a cut voice (the recognizer
                // would hear the whole recording again, the words that went included).
                live.card.setShortenShown(false, animated: true)
                live.card.setRecordMoreShown(false, animated: true)
            })
        })
    }

    /// The light goes; `outcome` says why when nothing was cut.
    private func stopLiveShortening(_ live: Live, outcome: ChatInputDictationShortenOutcome?) {
        live.isShortening = false
        live.shortenDisposable.set(nil)
        live.textEffect.stopProcessingLight()
        live.card.setShortening(false)
        guard let outcome, let panel = self.panel, let strings = panel.presentationInterfaceState?.strings else {
            return
        }
        let text: String
        switch outcome {
        case .shortened:
            return
        case .nothingToCut:
            text = strings.Chat_Dictation_ShortenNothing
            // Nothing to cut now is nothing to cut later: it goes.
            live.card.setShortenShown(false, animated: true)
        case .failed:
            text = strings.Chat_Dictation_ShortenError
        }
        self.haptic.error()
        panel.interfaceInteraction?.displayUndo(.info(title: nil, text: text, timeout: nil, customUndoText: nil))
    }
}

/// The transcript of the shortened voice: the words kept, as the live card shows them, each at its time in the new voice.
func chatInputDictationShortenedTranscript(_ transcript: ChatInputDictationSession.Transcript, kept: Set<Int>, plan: ChatInputDictationShortenPlan) -> ChatInputDictationSession.Transcript {
    let built = chatInputDictationBuildText(transcript, kept: kept)
    var segments: [ChatInputDictationSession.Transcript.Segment] = []
    for index in kept.sorted() {
        guard let range = built.wordRanges[index] else {
            continue
        }
        let segment = transcript.segments[index]
        segments.append(ChatInputDictationSession.Transcript.Segment(
            range: range,
            start: chatInputDictationShortenedTime(segment.start, kept: plan.kept),
            end: chatInputDictationShortenedTime(segment.end, kept: plan.kept)
        ))
    }
    return ChatInputDictationSession.Transcript(finalized: built.text, volatile: "", segments: segments)
}
