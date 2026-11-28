import AVFoundation
import Foundation
import WhisperKit

/// Tale til tekst med WhisperKit (Whisper kjørt med Core ML på telefonen).
///
/// Første gang lastes Whisper-modellen ned fra Hugging Face (argmaxinc/whisperkit-coreml).
/// Deretter fungerer den uten nett.
@MainActor
final class SpeechRecognizer {
    /// Velger Whisper-modell etter hvor mye minne enheten har:
    /// - 6 GB eller mer (iPad Pro M1/M2, nyere iPhone Pro): large-v3 turbo, best kvalitet for bengali (ca. 630 MB).
    /// - Ellers: "openai_whisper-small", et kompromiss for norsk og bengali (ca. 250 MB).
    /// "openai_whisper-base" er enda mindre og raskere om det skulle trengs.
    static let modelName: String = {
        let gigabyte = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824
        return gigabyte >= 5.5 ? "openai_whisper-large-v3-v20240930_turbo_632MB" : "openai_whisper-small"
    }()

    private var whisper: WhisperKit?
    private var recorder: AVAudioRecorder?
    private let recordingURL = FileManager.default.temporaryDirectory.appendingPathComponent("opptak.wav")

    var isRecording: Bool { recorder?.isRecording ?? false }

    func load() async throws {
        guard whisper == nil else { return }
        let config = WhisperKitConfig(model: Self.modelName, verbose: false, prewarm: true, load: true, download: true)
        whisper = try await WhisperKit(config)
    }

    func requestPermission() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    func startRecording() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .spokenAudio, options: [.defaultToSpeaker, .allowBluetoothHFP])
        try session.setActive(true)

        // Whisper vil ha 16 kHz mono.
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatLinearPCM),
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
        ]
        recorder = try AVAudioRecorder(url: recordingURL, settings: settings)
        recorder?.record()
    }

    /// Stopper opptaket og returnerer teksten som ble sagt.
    func stopAndTranscribe(language: Language) async throws -> String {
        recorder?.stop()
        recorder = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)

        try await load()
        guard let whisper else { return "" }

        let options = DecodingOptions(
            task: .transcribe,
            language: language.whisperCode,
            temperature: 0,
            usePrefillPrompt: true,
            detectLanguage: false,
            skipSpecialTokens: true,
            withoutTimestamps: true
        )
        let results = try await whisper.transcribe(audioPath: recordingURL.path, decodeOptions: options)
        return results
            .map(\.text)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
