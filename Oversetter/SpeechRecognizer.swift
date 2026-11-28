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

    /// Med mye minne trengs ikke «prewarm» (den senker bare toppbruken av minne, men dobler lastetiden).
    private static let usePrewarm: Bool = ProcessInfo.processInfo.physicalMemory < 5_900_000_000

    /// Laster ned (første gang) og laster Whisper. `progress` får meldinger som vises i appen.
    func load(progress: @escaping @MainActor @Sendable (String) -> Void = { _ in }) async throws {
        guard whisper == nil else { return }
        let start = Date()

        // 1. Nedlasting (hopper raskt over filer som allerede er lastet ned)
        progress("Checking Whisper model …")
        let folder = try await WhisperKit.download(variant: Self.modelName, progressCallback: { fremdrift in
            let prosent = Int((fremdrift.fractionCompleted * 100).rounded())
            Task { @MainActor in
                progress("Downloading Whisper: \(prosent) % (about 630 MB, only the first time)")
            }
        })
        print(String(format: "[Oversetter] Whisper lastet ned/funnet (%.1f s)", Date().timeIntervalSince(start)))

        // 2. Klargjøring og lasting. Første gang må iPadOS/iOS tilpasse modellen til Neural Engine,
        //    det kan ta flere minutter uten at noe annet skjer. Vis derfor en klokke.
        let config = WhisperKitConfig(
            model: Self.modelName,
            modelFolder: folder.path,
            verbose: true, // WhisperKit skriver da fremdrift til Xcode-konsollen
            logLevel: .info,
            prewarm: false,
            load: false,
            download: false
        )
        let kit = try await WhisperKit(config)

        if Self.usePrewarm {
            try await withClock("Preparing Whisper", progress: progress) {
                try await kit.prewarmModels()
            }
        }
        try await withClock("Loading Whisper (the first time can take several minutes)", progress: progress) {
            try await kit.loadModels()
        }
        whisper = kit
        print(String(format: "[Oversetter] Whisper klar (%.1f s)", Date().timeIntervalSince(start)))
    }

    /// Kjører `work` og oppdaterer meldingen hvert sekund med tiden som har gått (f.eks. «… 1:05»).
    private func withClock(
        _ message: String,
        progress: @escaping @MainActor @Sendable (String) -> Void,
        _ work: () async throws -> Void
    ) async throws {
        let start = Date()
        let clock = Task { @MainActor in
            while !Task.isCancelled {
                let sekunder = Int(Date().timeIntervalSince(start))
                progress(String(format: "%@ … %d:%02d", message, sekunder / 60, sekunder % 60))
                try? await Task.sleep(for: .seconds(1))
            }
        }
        defer { clock.cancel() }
        try await work()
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
    func stopAndTranscribe(
        language: Language,
        progress: @escaping @MainActor @Sendable (String) -> Void = { _ in }
    ) async throws -> String {
        recorder?.stop()
        recorder = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)

        try await load(progress: progress)
        guard let whisper else { return "" }
        progress("Recognizing speech …")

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
