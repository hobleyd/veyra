import AVFoundation
import Speech
import SwiftUI

/// The playing song's lyrics: looked up, or else generated once from the
/// downloaded file. The engine keeps them for next time.
@MainActor
final class LyricsModel: ObservableObject {
    enum Status { case idle, looking, generating, ready, unavailable }

    typealias Progress = @MainActor ([LyricLine]) -> Void

    @Published private(set) var lines: [LyricLine] = []
    @Published private(set) var status = Status.idle
    /// Made by speech recognition, so likely to have mistakes.
    @Published private(set) var isGenerated = false

    private let service: MusicService
    private let generate: (URL, @escaping Progress) async throws -> [LyricLine]
    /// Bumped by every load, so a slow one finishing late can't take over.
    private var token = 0

    init(service: MusicService = EngineMusicService.shared,
         generate: @escaping (URL, @escaping Progress) async throws -> [LyricLine] = Transcriber.lines) {
        self.service = service
        self.generate = generate
    }

    /// Nil clears them. Cancelling the task (the song changed, the slideshow
    /// closed) stops the work.
    func load(_ song: Song?) async {
        token += 1
        let mine = token
        lines = []
        isGenerated = false
        guard let song else {
            status = .idle
            return
        }
        status = .looking
        do {
            let found = try await service.lyrics(for: song)
            guard mine == token else { return }
            if found.source != .none {
                isGenerated = found.source == .generated
                finish(with: found.lines)
                return
            }
            // A stream can't be transcribed: it needs the whole file.
            guard let url = song.playbackURL, url.isFileURL else {
                finish(with: [])
                return
            }
            status = .generating
            isGenerated = true
            let made = try await generate(url) { [weak self] soFar in
                guard let self, mine == self.token else { return }
                self.lines = soFar
            }
            try Task.checkCancellation()
            try? await service.saveGeneratedLyrics(songId: song.id, lines: made)
            guard mine == token else { return }
            finish(with: made)
        } catch {
            // Offline, or this iPhone can't transcribe. Not saved, so it's
            // tried again next time.
            guard mine == token else { return }
            finish(with: [])
        }
    }

    private func finish(with lines: [LyricLine]) {
        self.lines = lines
        status = lines.isEmpty ? .unavailable : .ready
    }
}

/// Turns a song file into timed lines with Apple's speech recognition, which
/// runs entirely on the iPhone. It's made for talking, not singing, so it
/// misses and mishears words; the least certain are dropped.
enum Transcriber {
    enum Failure: Error { case unsupported, waitingForWifi }

    @MainActor
    static func lines(of url: URL, progress: @escaping LyricsModel.Progress) async throws -> [LyricLine] {
        guard SpeechTranscriber.isAvailable,
              let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale.current) else {
            throw Failure.unsupported
        }
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [],
                                            attributeOptions: [.audioTimeRange, .transcriptionConfidence])
        // The language's model is downloaded by iOS the first time.
        if await AssetInventory.status(forModules: [transcriber]) != .installed {
            guard !SyncMonitor.shared.onMobileData else { throw Failure.waitingForWifi }
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                try await request.downloadAndInstall()
            }
        }
        let file = try AVAudioFile(forReading: url)
        let analyzer = SpeechAnalyzer(modules: [transcriber])

        let listening = Task { @MainActor in
            var words: [HeardWord] = []
            for try await result in transcriber.results {
                words += heardWords(in: result.text)
                progress(LyricTiming.lines(from: words))
            }
            return words
        }
        do {
            try await withTaskCancellationHandler {
                if let end = try await analyzer.analyzeSequence(from: file) {
                    try await analyzer.finalizeAndFinish(through: end)
                } else {
                    await analyzer.cancelAndFinishNow()
                }
            } onCancel: {
                listening.cancel()
                Task { await analyzer.cancelAndFinishNow() }
            }
            let words = try await listening.value
            try Task.checkCancellation()
            return LyricTiming.lines(from: words)
        } catch {
            listening.cancel()
            await analyzer.cancelAndFinishNow()
            throw error
        }
    }

    private static func heardWords(in text: AttributedString) -> [HeardWord] {
        text.runs.compactMap { run in
            guard let range = run[AttributeScopes.SpeechAttributes.TimeRangeAttribute.self] else { return nil }
            return HeardWord(text: String(text[run.range].characters),
                             start: range.start.seconds, end: range.end.seconds,
                             confidence: run[AttributeScopes.SpeechAttributes.ConfidenceAttribute.self] ?? 1)
        }
    }
}

/// The line being sung, large, over the slideshow.
struct LyricsOverlay: View {
    @ObservedObject var lyrics: LyricsModel
    /// Asked for the time here, as the player only publishes it twice a second.
    let player: Player
    var fontSize: CGFloat = 34

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.1)) { _ in
            let time = player.time
            let line = player.isLoading || !time.isFinite ? nil : LyricTiming.line(at: time, in: lyrics.lines)
            ZStack {
                if let line {
                    VStack(spacing: 10) {
                        Text(line.text)
                            .font(.system(size: fontSize, weight: .heavy, design: .rounded))
                            .minimumScaleFactor(0.5)
                            .multilineTextAlignment(.center)
                        if lyrics.isGenerated {
                            Text("Auto-generated").font(.system(size: fontSize * 0.36)).opacity(0.7)
                        }
                    }
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.9), radius: 2)
                    .shadow(color: .black.opacity(0.6), radius: 12)
                    .padding(.horizontal, 24)
                    .id(line.time)
                    .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.easeInOut(duration: 0.25), value: line)
        }
        .allowsHitTesting(false)
    }
}
