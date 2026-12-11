import Foundation
import ChatInputDictationEngine
import OpusBinding
import AudioWaveform

// Shorten: a voice draft written out live (`ChatInputDictationLiveCard`) is cut down to what is said in it. The filler
// words, the repeats and the long pauses go from the voice itself, not only from its text: the message is still sent as
// a voice message, and it takes less time to listen to.
//
// What goes is decided word by word: each word of the transcript has the times it was said at
// (`DictationTranscript.Segment`). The AI's "voice" style (what Enhance does without a style) cleans the transcript up;
// a word it dropped goes, a word it rewrote stays, since the voice says what it says. Without the AI's text, filler words
// and a word said twice in a row go. Between the words that stay a pause is kept, as long as a natural one.

/// What Shorten cuts from a voice draft.
public struct ChatInputDictationShortenPlan: Equatable {
    /// The words that go, as indices in the transcript's segments.
    public var removed: Set<Int>
    /// The parts of the recording that stay, in order, in seconds.
    public var kept: [Range<Double>]
    /// How long the voice is now (the part its trim handles keep) and how long it will be.
    public var duration: Double
    public var shortenedDuration: Double

    public init(removed: Set<Int>, kept: [Range<Double>], duration: Double, shortenedDuration: Double) {
        self.removed = removed
        self.kept = kept
        self.duration = duration
        self.shortenedDuration = shortenedDuration
    }
}

/// The numbers the cut is made with.
enum ChatInputDictationShortenTiming {
    /// Where words went, the words on either side are joined as two words said one after the other are; after a comma
    /// and after a sentence the pause is longer, as it is when one speaks.
    static let wordPause: Double = 0.14
    static let commaPause: Double = 0.24
    static let sentencePause: Double = 0.36
    /// A pause longer than this is a pause to think: it is shortened to `thinkingPause`.
    static let longPause: Double = 0.7
    static let thinkingPause: Double = 0.36
    /// Kept before the first word (the breath in) and after the last one (its sound dying away).
    static let leadIn: Double = 0.15
    static let leadOut: Double = 0.25
    /// Recognizers place a word's edges only roughly: at least this much of a pause stays on either side of a word kept.
    static let edgeMargin: Double = 0.06
    /// A cut shorter than this is not made.
    static let minimumCut: Double = 0.08
    /// Shorten is offered for this much saved, at least.
    static let minimumSaving: Double = 0.8
    /// A run of words the AI dropped that is longer than this is what was said, not a filler: it stays.
    static let maximumDroppedRun = 5
    /// An AI text that drops more than this share of the words has summed the voice up rather than cleaned it: the rules
    /// decide instead.
    static let maximumDroppedShare: Double = 0.4
}

/// Words that say nothing, alone or in pairs, as Shorten's rules know them (lower-cased).
private let chatInputDictationShortenFillers: Set<String> = [
    "um", "umm", "uh", "uhh", "uhm", "er", "erm", "ah", "eh", "hmm", "mm", "mhm",
    "э", "ээ", "эм", "эээ", "мм", "ммм", "ну", "типа", "короче"
]
private let chatInputDictationShortenFillerPairs: Set<String> = [
    "you know", "i mean", "как бы", "в общем", "это самое", "так сказать"
]

/// A word as words are compared: lower-cased, its letters and digits only.
func chatInputDictationShortenToken(_ word: String) -> String {
    return String(word.lowercased().filter { $0.isLetter || $0.isNumber })
}

/// The positions in `words` that `cleaned` leaves out. The two are lined up word by word (their longest common
/// subsequence). Between two words they share, the words of `words` with no counterpart go only where nothing stands in
/// their place in `cleaned` (they were dropped); where something does, they were rewritten, and they stay.
func chatInputDictationShortenDropped(words: [String], cleaned: [String]) -> Set<Int> {
    let n = words.count
    let m = cleaned.count
    guard n > 0 else {
        return []
    }
    // lengths[i][j]: how many words words[i...] and cleaned[j...] share, in order.
    var lengths = [[Int]](repeating: [Int](repeating: 0, count: m + 1), count: n + 1)
    if m > 0 {
        for i in stride(from: n - 1, through: 0, by: -1) {
            for j in stride(from: m - 1, through: 0, by: -1) {
                if words[i] == cleaned[j] {
                    lengths[i][j] = lengths[i + 1][j + 1] + 1
                } else {
                    lengths[i][j] = max(lengths[i + 1][j], lengths[i][j + 1])
                }
            }
        }
    }
    var dropped = Set<Int>()
    var run: [Int] = []
    var isRewritten = false
    func closeRun() {
        if !isRewritten && run.count <= ChatInputDictationShortenTiming.maximumDroppedRun {
            dropped.formUnion(run)
        }
        run = []
        isRewritten = false
    }
    var i = 0
    var j = 0
    while i < n {
        if j < m && words[i] == cleaned[j] {
            closeRun()
            i += 1
            j += 1
        } else if j < m && lengths[i][j + 1] >= lengths[i + 1][j] {
            // A word of the AI's own between the two shared words: what is there was rewritten.
            isRewritten = true
            j += 1
        } else {
            run.append(i)
            i += 1
        }
    }
    if j < m {
        isRewritten = true
    }
    closeRun()
    return dropped
}

/// The positions in `words` (tokens) that the rules take out: filler words, alone or in pairs, and a word or a pair of
/// words said again at once (the first time goes).
func chatInputDictationShortenRuleDropped(words: [String]) -> Set<Int> {
    var dropped = Set<Int>()
    var index = 0
    while index < words.count {
        let word = words[index]
        if index + 1 < words.count, chatInputDictationShortenFillerPairs.contains(word + " " + words[index + 1]) {
            dropped.formUnion([index, index + 1])
            index += 2
            continue
        }
        if chatInputDictationShortenFillers.contains(word) {
            dropped.insert(index)
        } else if index + 1 < words.count, words[index + 1] == word, !word.isEmpty {
            dropped.insert(index)
        } else if index + 3 < words.count, words[index] == words[index + 2], words[index + 1] == words[index + 3] {
            dropped.formUnion([index, index + 1])
            index += 2
            continue
        }
        index += 1
    }
    return dropped
}

/// What Shorten does to a voice draft of `duration` seconds whose words are `transcript`'s, `trimRange` the part its
/// trim handles keep (nil: all of it). `cleanedText` is the AI's clean copy of the text shown (nil: the rules decide).
/// Nil when there is too little to cut.
public func chatInputDictationShortenPlan(transcript: DictationTranscript, cleanedText: String?, trimRange: Range<Double>?, duration: Double) -> ChatInputDictationShortenPlan? {
    let text = transcript.text as NSString
    let start = max(0.0, trimRange?.lowerBound ?? 0.0)
    let end = min(duration, trimRange?.upperBound ?? duration)
    guard end > start else {
        return nil
    }
    // The words in play: those whose middle is inside the part kept, as the live card shows them.
    var indices: [Int] = []
    var tokens: [String] = []
    for (index, segment) in transcript.segments.enumerated() {
        guard NSMaxRange(segment.range) <= text.length else {
            continue
        }
        let middle = (segment.start + segment.end) * 0.5
        guard middle >= start && middle <= end else {
            continue
        }
        indices.append(index)
        tokens.append(chatInputDictationShortenToken(text.substring(with: segment.range)))
    }
    guard !indices.isEmpty else {
        return nil
    }

    var droppedPositions: Set<Int>
    if let cleanedText {
        let cleaned = cleanedText.components(separatedBy: .whitespacesAndNewlines).map(chatInputDictationShortenToken).filter { !$0.isEmpty }
        droppedPositions = chatInputDictationShortenDropped(words: tokens, cleaned: cleaned)
        if Double(droppedPositions.count) > Double(tokens.count) * ChatInputDictationShortenTiming.maximumDroppedShare {
            droppedPositions = chatInputDictationShortenRuleDropped(words: tokens)
        }
    } else {
        droppedPositions = chatInputDictationShortenRuleDropped(words: tokens)
    }
    // A word that is only punctuation to the recognizer has nothing to say: it never decides a cut.
    for (position, token) in tokens.enumerated() where token.isEmpty {
        droppedPositions.remove(position)
    }

    let keptPositions = (0 ..< indices.count).filter { !droppedPositions.contains($0) }
    guard let firstKept = keptPositions.first, let lastKept = keptPositions.last else {
        return nil
    }
    let segments = transcript.segments

    var kept: [Range<Double>] = []
    var rangeStart = max(start, segments[indices[firstKept]].start - ChatInputDictationShortenTiming.leadIn)
    for (previous, next) in zip(keptPositions, keptPositions.dropFirst()) {
        let a = segments[indices[previous]]
        let b = segments[indices[next]]
        let gap = b.start - a.end
        let removed = (previous + 1 ..< next).map { segments[indices[$0]] }
        var target: Double?
        if !removed.isEmpty {
            // What the words that went leave between those that stay: a pause, as long as the punctuation says.
            let between = text.substring(with: NSRange(location: NSMaxRange(a.range), length: max(0, b.range.location - NSMaxRange(a.range))))
            if between.rangeOfCharacter(from: CharacterSet(charactersIn: ".!?;:…")) != nil {
                target = ChatInputDictationShortenTiming.sentencePause
            } else if between.contains(",") {
                target = ChatInputDictationShortenTiming.commaPause
            } else {
                target = ChatInputDictationShortenTiming.wordPause
            }
        } else if gap > ChatInputDictationShortenTiming.longPause {
            target = ChatInputDictationShortenTiming.thinkingPause
        }
        guard let pause = target, gap - pause >= ChatInputDictationShortenTiming.minimumCut else {
            continue
        }
        // Half of the pause after the word before, half before the word after; with words cut out right against them,
        // the cut goes up to their edges.
        var after = max(pause * 0.5, ChatInputDictationShortenTiming.edgeMargin)
        var before = after
        if let first = removed.first {
            after = min(after, max(0.0, first.start - a.end))
        }
        if let last = removed.last {
            before = min(before, max(0.0, b.start - last.end))
        }
        let cutStart = a.end + after
        let cutEnd = b.start - before
        guard cutEnd - cutStart >= ChatInputDictationShortenTiming.minimumCut else {
            continue
        }
        kept.append(rangeStart ..< cutStart)
        rangeStart = cutEnd
    }
    let rangeEnd = min(end, segments[indices[lastKept]].end + ChatInputDictationShortenTiming.leadOut)
    if rangeEnd > rangeStart {
        kept.append(rangeStart ..< rangeEnd)
    }

    let length = end - start
    let shortenedLength = kept.reduce(0.0, { $0 + ($1.upperBound - $1.lowerBound) })
    guard length - shortenedLength >= ChatInputDictationShortenTiming.minimumSaving else {
        return nil
    }
    return ChatInputDictationShortenPlan(removed: Set(droppedPositions.map { indices[$0] }), kept: kept, duration: length, shortenedDuration: shortenedLength)
}

/// Where a moment of the recording is once only `kept` of it stays: a moment inside a cut is where the cut is.
public func chatInputDictationShortenedTime(_ time: Double, kept: [Range<Double>]) -> Double {
    var result = 0.0
    for range in kept {
        if time <= range.lowerBound {
            break
        }
        result += min(time, range.upperBound) - range.lowerBound
    }
    return result
}

/// A voice draft cut by Shorten: an Ogg Opus stream as the recorder writes one, its length, its waveform (the 5-bit
/// bitstream of a voice message) and its encoder's state, which lets the recording go on from it.
public struct ChatInputDictationShortenedVoice {
    public var data: Data
    public var duration: Double
    public var waveform: Data
    public var resumeData: Data?
}

/// The recording at `path` (Ogg Opus, as `ManagedAudioRecorder` writes it) with only `kept` of it, its pieces joined
/// with short fades so that no cut clicks, encoded again as the recorder encodes. Decoding and encoding a voice takes a
/// while: call it off the main queue.
public func chatInputDictationCutVoice(path: String, kept: [Range<Double>]) -> ChatInputDictationShortenedVoice? {
    // As the recorder records: 48 kHz, mono, 16 bits, 20 ms a frame.
    let sampleRate = 48000.0
    let frameSamples = 960
    // 8 ms in and out of every piece.
    let fadeSamples = 384

    let ranges: [Range<Int>] = kept.compactMap { range in
        let lower = max(0, Int((range.lowerBound * sampleRate).rounded()))
        let upper = Int((range.upperBound * sampleRate).rounded())
        return upper > lower ? lower ..< upper : nil
    }
    guard !ranges.isEmpty, let reader = OggOpusReader(path: path) else {
        return nil
    }
    let dataItem = TGDataItem()
    let writer = TGOggOpusWriter()
    guard writer.begin(with: dataItem) else {
        return nil
    }

    var frame = [Int16](repeating: 0, count: frameSamples)
    var frameFill = 0
    // The loudest sample of each frame written, for the waveform.
    var framePeaks: [Int16] = []
    var didFail = false
    func writeFrame() {
        var peak: Int16 = 0
        for sample in frame {
            let magnitude = sample == Int16.min ? Int16.max : abs(sample)
            if magnitude > peak {
                peak = magnitude
            }
        }
        framePeaks.append(peak)
        let written = frame.withUnsafeMutableBytes { bytes -> Bool in
            return writer.writeFrame(bytes.baseAddress!.assumingMemoryBound(to: UInt8.self), frameByteCount: UInt(bytes.count))
        }
        if !written {
            didFail = true
        }
        frameFill = 0
    }

    let bufferSamples = 9600
    var buffer = [Int16](repeating: 0, count: bufferSamples)
    var position = 0
    var rangeIndex = 0
    while rangeIndex < ranges.count && !didFail {
        let read = Int(buffer.withUnsafeMutableBytes { bytes -> Int32 in
            return reader.read(bytes.baseAddress!, bufSize: Int32(bufferSamples))
        })
        if read <= 0 {
            break
        }
        for offset in 0 ..< read {
            let sourceIndex = position + offset
            while rangeIndex < ranges.count && sourceIndex >= ranges[rangeIndex].upperBound {
                rangeIndex += 1
            }
            guard rangeIndex < ranges.count else {
                break
            }
            let range = ranges[rangeIndex]
            guard sourceIndex >= range.lowerBound else {
                continue
            }
            var sample = buffer[offset]
            let edge = min(sourceIndex - range.lowerBound, range.upperBound - 1 - sourceIndex)
            if edge < fadeSamples {
                sample = Int16(Float(sample) * Float(edge) / Float(fadeSamples))
            }
            frame[frameFill] = sample
            frameFill += 1
            if frameFill == frameSamples {
                writeFrame()
            }
        }
        position += read
    }
    if frameFill > 0 && !didFail {
        // The last frame, filled out with silence.
        for index in frameFill ..< frameSamples {
            frame[index] = 0
        }
        writeFrame()
    }
    guard !didFail, !framePeaks.isEmpty else {
        return nil
    }

    // The encoder's state, as the recorder keeps it for a recording that goes on, taken before the stream is finished.
    var resumeData: Data?
    if let state = writer.pause() as? [String: Any] {
        resumeData = try? JSONSerialization.data(withJSONObject: state, options: [])
    }
    guard writer.writeFrame(nil, frameByteCount: 0), let data = dataItem.data() else {
        return nil
    }
    return ChatInputDictationShortenedVoice(data: data, duration: writer.encodedDuration(), waveform: chatInputDictationVoiceWaveform(framePeaks: framePeaks), resumeData: resumeData)
}

/// A voice message's waveform from the loudest sample of each of its frames, made as `ManagedAudioRecorder` makes one:
/// 100 bars, the loudest of their frames, scaled against 1.8 times their average (2500 at least) to 0...31.
func chatInputDictationVoiceWaveform(framePeaks: [Int16]) -> Data {
    let count = 100
    var bars = [Int16](repeating: 0, count: count)
    for (index, peak) in framePeaks.enumerated() {
        let bar = index * count / framePeaks.count
        if bars[bar] < peak {
            bars[bar] = peak
        }
    }
    let sum = bars.reduce(Int64(0), { $0 + Int64($1) })
    let calculatedPeak = max(Int64(2500), Int64(Double(sum) * 1.8 / Double(count)))
    for index in 0 ..< count {
        let value = min(Int64(bars[index]), calculatedPeak) * 31 / calculatedPeak
        bars[index] = Int16(clamping: min(31, value))
    }
    let samples = bars.withUnsafeBytes { Data($0) }
    return AudioWaveform(samples: samples, peak: 31).makeBitstream()
}
