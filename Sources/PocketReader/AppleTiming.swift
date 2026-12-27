import AVFoundation
import ReaderCore
import Speech
import os

/// Playback already has pause estimates. Refine them serially without blocking synthesis.
@MainActor
final class AppleTiming {
    private struct Job {
        let words: [Token]
        let samples: [Float]
        let pauses: [Span]
        let apply: ([Double]) -> Void
    }

    private var queue: [Job] = []
    private var worker: Task<Void, Never>?
    private var retryAfter = Date.distantPast
    private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "PocketReader", category: "WordTiming")

    func cancel() {
        worker?.cancel()
        worker = nil
        queue.removeAll()
    }

    func refine(_ words: [Token], samples: [Float], pauses: [Span], apply: @escaping ([Double]) -> Void) {
        guard !words.isEmpty, !samples.isEmpty, Date() >= retryAfter else { return }
        // Keep memory bounded during a first-use asset download.
        if queue.count == 4 { queue.removeFirst() }
        queue.append(Job(words: words, samples: samples, pauses: pauses, apply: apply))
        guard worker == nil else { return }
        worker = Task {
            defer { if !Task.isCancelled { worker = nil } }
            do {
                guard SpeechTranscriber.isAvailable else { throw CocoaError(.featureUnsupported) }
                let module = AppleSpeech.transcriber()
                if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
                    try await request.downloadAndInstall()
                }
                guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]) else {
                    throw CocoaError(.featureUnsupported)
                }
                while !Task.isCancelled, !queue.isEmpty {
                    let job = queue.removeFirst()
                    let heard = try await AppleSpeech.recognize(job.samples, format: format)
                    try Task.checkCancellation()
                    guard !heard.isEmpty else { continue }
                    let starts = Adaptive.starts(words: job.words, duration: Double(job.samples.count) / 24_000,
                                                 pauses: job.pauses, heard: heard)
                    job.apply(starts)
                    log.info("Apple timing processed \(starts.count) source words with \(heard.count) speech marks")
                }
            } catch {
                guard !Task.isCancelled else { return }
                log.notice("Using pause timing: \(error.localizedDescription, privacy: .public)")
                retryAfter = Date().addingTimeInterval(30)
                queue.removeAll()
            }
        }
    }
}
