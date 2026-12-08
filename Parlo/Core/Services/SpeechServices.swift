import AVFoundation
import Foundation
import NaturalLanguage
import ParloKit
import Speech
import SwiftData

/// Reads replies aloud with the system voice or a provider's speech model.
@Observable
final class SpeechPlayer: NSObject {
    static let shared = SpeechPlayer()

    /// The message being read, or prepared for reading.
    private(set) var speakingID: UUID?
    private(set) var isPreparing = false
    var errorMessage: String?

    @ObservationIgnored private let synthesizer = AVSpeechSynthesizer()
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var utterance: AVSpeechUtterance?
    @ObservationIgnored private var task: Task<Void, Never>?

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func isSpeaking(_ id: UUID) -> Bool { speakingID == id }

    /// Starts reading, or stops when this message is already being read.
    func toggle(_ text: String, id: UUID, context: ModelContext) {
        if speakingID == id {
            stop()
        } else {
            speak(text, id: id, context: context)
        }
    }

    func speak(_ markdown: String, id: UUID, context: ModelContext) {
        stop()
        let text = SpeechText.plain(fromMarkdown: markdown)
        guard !text.isEmpty else { return }
        speakingID = id
        activateAudioSession()
        switch MediaSettings.speechEngine {
        case .system:
            let utterance = Self.utterance(for: text)
            self.utterance = utterance
            synthesizer.speak(utterance)
        case .cloud:
            isPreparing = true
            task = Task {
                do {
                    let (endpoint, model, _) = try MediaService.speech.endpoint(in: context)
                    let voice = UserDefaults.standard.string(forKey: MediaSettings.cloudVoiceKey) ?? "alloy"
                    let audio = try await SpeechSynthesisClient(endpoint: endpoint).synthesize(text, model: model, voice: voice.isEmpty ? "alloy" : voice)
                    guard !Task.isCancelled, speakingID == id else { return }
                    let player = try AVAudioPlayer(data: audio)
                    player.delegate = self
                    self.player = player
                    isPreparing = false
                    player.play()
                } catch {
                    guard !Task.isCancelled else { return }
                    errorMessage = error.localizedDescription
                    finish()
                }
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        if synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
        player?.stop()
        finish()
    }

    private func finish() {
        player = nil
        utterance = nil
        speakingID = nil
        isPreparing = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func activateAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio)
        try? session.setActive(true)
    }

    /// An utterance in the chosen voice, or a voice for the text's language.
    static func utterance(for text: String) -> AVSpeechUtterance {
        let utterance = AVSpeechUtterance(string: text)
        let defaults = UserDefaults.standard
        if let identifier = defaults.string(forKey: MediaSettings.systemVoiceKey), !identifier.isEmpty,
           let voice = AVSpeechSynthesisVoice(identifier: identifier) {
            utterance.voice = voice
        } else if let language = NLLanguageRecognizer.dominantLanguage(for: text) {
            utterance.voice = AVSpeechSynthesisVoice(language: language.rawValue)
        }
        let rate = defaults.object(forKey: MediaSettings.speechRateKey) as? Double ?? 1
        utterance.rate = min(max(AVSpeechUtteranceDefaultSpeechRate * Float(rate), AVSpeechUtteranceMinimumSpeechRate), AVSpeechUtteranceMaximumSpeechRate)
        return utterance
    }
}

extension SpeechPlayer: AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let finished = ObjectIdentifier(utterance)
        Task { @MainActor in self.finish(ifPlaying: finished) }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let finished = ObjectIdentifier(player)
        Task { @MainActor in self.finish(ifPlaying: finished) }
    }

    /// Ends reading when what finished is what is playing now, not something
    /// an earlier Read Aloud started. The synthesizer can still report that
    /// it is speaking while it tells its delegate it finished.
    private func finish(ifPlaying finished: ObjectIdentifier) {
        let current = utterance.map(ObjectIdentifier.init) ?? player.map(ObjectIdentifier.init)
        guard current == finished else { return }
        finish()
    }
}

/// Records speech from the microphone and turns it into text, on device or
/// with a provider's transcription model.
@Observable
final class VoiceInput {
    enum State: Equatable {
        case idle
        case recording
        case transcribing
    }

    private(set) var state: State = .idle
    /// Recording loudness, 0…1, for the level meter.
    private(set) var level: Double = 0

    @ObservationIgnored private var recorder: AVAudioRecorder?
    @ObservationIgnored private var meterTask: Task<Void, Never>?

    private var fileURL: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("voice-input.m4a")
    }

    func start() async throws {
        guard state == .idle else { return }
        guard await AVAudioApplication.requestRecordPermission() else {
            throw ProviderError.unavailable(String(localized: "Allow microphone access for Parlo in Settings to use voice input."))
        }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement)
        try session.setActive(true)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
        ]
        try? FileManager.default.removeItem(at: fileURL)
        let recorder = try AVAudioRecorder(url: fileURL, settings: settings)
        recorder.isMeteringEnabled = true
        guard recorder.record() else {
            throw ProviderError.unavailable(String(localized: "Recording couldn’t start."))
        }
        self.recorder = recorder
        state = .recording
        meterTask = Task {
            while !Task.isCancelled, let recorder = self.recorder, recorder.isRecording {
                recorder.updateMeters()
                // -50 dB and below is silence.
                level = Double(max(0, min(1, (recorder.averagePower(forChannel: 0) + 50) / 50)))
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    /// Stops recording and returns what was said.
    func finish(context: ModelContext) async throws -> String {
        guard state == .recording, let recorder else { return "" }
        recorder.stop()
        endRecording()
        state = .transcribing
        defer {
            state = .idle
            try? FileManager.default.removeItem(at: fileURL)
        }
        switch MediaSettings.transcriptionEngine {
        case .onDevice:
            return try await Self.transcribeOnDevice(fileURL)
        case .cloud:
            let (endpoint, model, _) = try MediaService.transcription.endpoint(in: context)
            let audio = try Data(contentsOf: fileURL)
            return try await TranscriptionClient(endpoint: endpoint).transcribe(audio, filename: "voice.m4a", mimeType: "audio/mp4", model: model)
        }
    }

    func cancel() {
        recorder?.stop()
        endRecording()
        state = .idle
        try? FileManager.default.removeItem(at: fileURL)
    }

    private func endRecording() {
        meterTask?.cancel()
        meterTask = nil
        recorder = nil
        level = 0
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// Transcribes a recording with SpeechAnalyzer in the person's language,
    /// downloading the language's model the first time.
    nonisolated static func transcribeOnDevice(_ url: URL) async throws -> String {
        let file = try AVAudioFile(forReading: url)
        let preferred = Locale.preferredLanguages.map(Locale.init(identifier:)) + [Locale(identifier: "en-US")]
        if SpeechTranscriber.isAvailable {
            var chosen: Locale?
            for locale in preferred {
                if let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) { chosen = supported; break }
            }
            guard let locale = chosen else { throw unsupportedLanguage }
            let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                try await request.downloadAndInstall()
            }
            let analyzer = try await SpeechAnalyzer(inputAudioFile: file, modules: [transcriber], finishAfterFile: true)
            var text = ""
            for try await result in transcriber.results {
                text += String(result.text.characters)
            }
            withExtendedLifetime(analyzer) {}
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            var chosen: Locale?
            for locale in preferred {
                if let supported = await DictationTranscriber.supportedLocale(equivalentTo: locale) { chosen = supported; break }
            }
            guard let locale = chosen else { throw unsupportedLanguage }
            let transcriber = DictationTranscriber(locale: locale, preset: .longDictation)
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                try await request.downloadAndInstall()
            }
            let analyzer = try await SpeechAnalyzer(inputAudioFile: file, modules: [transcriber], finishAfterFile: true)
            var text = ""
            for try await result in transcriber.results {
                text += String(result.text.characters)
            }
            withExtendedLifetime(analyzer) {}
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private nonisolated static var unsupportedLanguage: ProviderError {
        .unavailable(String(localized: "On-device voice input doesn’t support your language yet. Choose a cloud model under Voice Input in Settings."))
    }
}
