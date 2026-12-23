import AVFoundation
import NaturalLanguage
import Observation
import Speech
import UIKit

/// Reads an answer out loud.
@MainActor
@Observable
final class Speaker: NSObject, AVSpeechSynthesizerDelegate {
    static let shared = Speaker()
    /// The answer that is being read.
    private(set) var reading: String?
    @ObservationIgnored private let voice = AVSpeechSynthesizer()

    override private init() {
        super.init()
        voice.delegate = self
    }

    func toggle(_ id: String, _ text: String) {
        let same = reading == id
        stop()
        guard !same else { return }
        let words = Self.spoken(text)
        guard !words.isEmpty else { return }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio, options: .duckOthers)
        try? AVAudioSession.sharedInstance().setActive(true)
        let piece = AVSpeechUtterance(string: words)
        if let language = NLLanguageRecognizer.dominantLanguage(for: words)?.rawValue {
            // The phone's own kind of English or German, not just any.
            let own = Locale.preferredLanguages.first { $0.hasPrefix(language) }
            piece.voice = AVSpeechSynthesisVoice(language: own ?? language) ?? AVSpeechSynthesisVoice(language: language)
        }
        reading = id
        voice.speak(piece)
    }

    func stop() {
        guard reading != nil else { return }
        reading = nil
        voice.stopSpeaking(at: .immediate)
    }

    /// Without signs and code, which nobody wants to hear.
    static func spoken(_ text: String) -> String {
        let plain = { (part: String) in String(Block.inline(part).characters) }
        return Block.parse(text).compactMap { block -> String? in
            switch block {
            case let .paragraph(text), let .quote(text), let .heading(_, text), let .item(_, _, text): plain(text)
            case .code: "Code."
            case let .table(rows): rows.dropFirst().map { $0.map(plain).joined(separator: ", ") }.joined(separator: ". ")
            case .rule: nil
            }
        }.joined(separator: "\n")
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            // Another answer may have started meanwhile.
            guard !self.voice.isSpeaking else { return }
            self.reading = nil
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }
}

/// Turns speech into text for the message box. On the phone itself when it can.
@MainActor
@Observable
final class Dictation {
    private(set) var isOn = false
    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var request: SFSpeechAudioBufferRecognitionRequest?
    @ObservationIgnored private var task: SFSpeechRecognitionTask?
    @ObservationIgnored private var session = 0

    struct Problem: LocalizedError { var errorDescription: String? }

    /// `heard` gets everything said so far, again and again.
    func start(language: String?, heard: @escaping @MainActor (String) -> Void) async throws {
        guard !isOn else { return }
        guard await Self.mayListen() else { throw Problem(errorDescription: "Allow the microphone and speech recognition for this app in the iPhone's Settings.") }
        let recognizer = language.flatMap { SFSpeechRecognizer(locale: Locale(identifier: $0)) } ?? SFSpeechRecognizer()
        guard let recognizer, recognizer.isAvailable else { throw Problem(errorDescription: "Speech recognition isn't available right now.") }
        Speaker.shared.stop()
        let audio = AVAudioSession.sharedInstance()
        try audio.setCategory(.record, mode: .measurement, options: .duckOthers)
        try audio.setActive(true, options: .notifyOthersOnDeactivation)
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
        let engine = AVAudioEngine()
        let format = engine.inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw Problem(errorDescription: "The microphone can't be used right now.") }
        Self.connect(engine, format, to: request)
        engine.prepare()
        try engine.start()
        self.engine = engine
        self.request = request
        session += 1
        let mine = session
        isOn = true
        task = Self.listen(recognizer, request) { [weak self] text, ended in
            Task { @MainActor in
                guard let self, self.session == mine, self.isOn else { return }
                if let text { heard(text) }
                if ended { self.stop() }
            }
        }
    }

    func stop() {
        guard isOn else { return }
        isOn = false
        engine?.stop()
        engine?.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        task?.cancel()
        engine = nil
        request = nil
        task = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // These hand over blocks that the system calls on its own threads, so they must not belong to the main one.

    private nonisolated static func connect(_ engine: AVAudioEngine, _ format: AVAudioFormat, to request: SFSpeechAudioBufferRecognitionRequest) {
        engine.inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in request.append(buffer) }
    }

    private nonisolated static func listen(_ recognizer: SFSpeechRecognizer, _ request: SFSpeechRecognitionRequest, _ report: @escaping @Sendable (String?, Bool) -> Void) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in report(result?.bestTranscription.formattedString, error != nil || result?.isFinal == true) }
    }

    private nonisolated static func mayListen() async -> Bool {
        let speech = await withCheckedContinuation { done in SFSpeechRecognizer.requestAuthorization { done.resume(returning: $0 == .authorized) } }
        guard speech else { return false }
        return await AVAudioApplication.requestRecordPermission()
    }
}
