import AVFoundation
import Foundation
import MediaPlayer
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

struct TtsPlaybackState: Equatable {
    var active: Bool = false
    var playing: Bool = false
    var bookId: String? = nil
    var bookTitle: String = ""
    var section: Int = 0
    var sentence: Int = 0
    var total: Int = 0
    var preparing: Bool = false
    var currentText: String = ""
    var voiceId: String = "zh-CN-YunjianNeural"
    var rate: Double = 1.0
    var sleepMode: String = "off"
    var sleepRemainingSec: TimeInterval? = nil
    var autoFollow: Bool = true
    var previewing: Bool = false
    var error: String? = nil
}

/// Process-wide Apple TTS controller using Rust Edge-TTS synthesis (1.0x MP3 LRU disk cache)
/// paired with `AVAudioPlayer` rate control, background audio session (iOS), and Now Playing controls.
@MainActor
final class AppleTtsPlayer: NSObject, ObservableObject, AVAudioPlayerDelegate {
    static let shared = AppleTtsPlayer()

    @Published private(set) var state = TtsPlaybackState()

    private let maxAhead = 12
    private let maxConsecutiveFailures = 4
    private let retryBackoffSec: [TimeInterval] = [1, 2, 4]

    private var currentSettings = TtsUserSettings.load()
    private var sentencesBySection: [Int: [String]] = [:]
    private var audioPlayer: AVAudioPlayer?
    private var previewPlayer: AVAudioPlayer?
    private var sessionSeq: UInt64 = 0
    private var previewSeq: UInt64 = 0
    private var playbackTask: Task<Void, Never>?
    private var sleepTask: Task<Void, Never>?
    private var artworkLoadTask: Task<Void, Never>?
    private var currentArtwork: MPMediaItemArtwork?
    private var currentArtworkBookId: String?
    private var userPaused = false
    private var chapterSleepOriginSection: Int?
    private var awaitingAudioEnd: CheckedContinuation<Bool, Never>?
    private var currentPlayingSection = 0
    private var currentPlayingSentence = 0
    private var currentPlayingTotal = 0

    override private init() {
        super.init()
        currentSettings = TtsUserSettings.load()
        state.voiceId = currentSettings.voiceId
        state.rate = currentSettings.rate
        setupRemoteCommands()
        observeAudioSessionInterruptions()
    }

    static func loadBookSettings(bookId: String) -> TtsUserSettings {
        var settings = TtsUserSettings.load()
        let bookRate = (try? ReaderEngineHolder.shared.engine().getBookTtsRate(bookId: bookId)) ?? 1.0
        settings.rate = clampTtsRate(bookRate)
        return settings
    }

    static func saveBookRate(bookId: String, rate: Double) {
        let clamped = clampTtsRate(rate)
        try? ReaderEngineHolder.shared.engine().setBookTtsRate(bookId: bookId, rate: clamped)
        CloudSyncActions.triggerDebouncedBookStateSync(bookId: bookId)
    }

    func setAutoFollow(_ autoFollow: Bool) {
        if state.autoFollow != autoFollow {
            state.autoFollow = autoFollow
        }
    }

    func start(
        bookId: String,
        bookTitle: String,
        startSection: Int,
        settings: TtsUserSettings,
        visibleSnippet: String? = nil
    ) {
        var resolved = settings
        resolved.rate = clampTtsRate(resolved.rate)
        resolved.save()
        currentSettings = resolved

        sessionSeq &+= 1
        let mySeq = sessionSeq
        cancelPlaybackTasks()
        resumeAwaitingContinuation(with: false)
        audioPlayer?.stop()
        audioPlayer = nil
        previewPlayer?.stop()
        previewPlayer = nil
        sentencesBySection.removeAll()
        userPaused = false
        chapterSleepOriginSection = nil

        configureAudioSessionIfNeeded(active: true)

        state = TtsPlaybackState(
            active: true,
            playing: false,
            bookId: bookId,
            bookTitle: bookTitle,
            section: max(0, startSection),
            sentence: 0,
            total: 0,
            preparing: true,
            currentText: "",
            voiceId: resolved.voiceId,
            rate: resolved.rate,
            sleepMode: state.sleepMode,
            sleepRemainingSec: state.sleepRemainingSec,
            autoFollow: true,
            previewing: false,
            error: nil
        )
        loadBookArtworkIfNeeded(bookId: bookId, bookTitle: bookTitle)
        updateNowPlaying()

        playbackTask = Task { [weak self] in
            guard let self else { return }
            await self.runQueueLoop(
                seq: mySeq,
                bookId: bookId,
                bookTitle: bookTitle,
                startSection: max(0, startSection),
                settings: resolved,
                visibleSnippet: visibleSnippet
            )
        }
    }

    func togglePause() {
        guard state.active else { return }
        if let player = audioPlayer {
            if player.isPlaying {
                userPaused = true
                player.pause()
                state.playing = false
            } else {
                userPaused = false
                configureAudioSessionIfNeeded(active: true)
                player.enableRate = true
                player.rate = Float(clampTtsRate(currentSettings.rate))
                player.play()
                state.playing = true
            }
            updateNowPlaying()
        } else {
            userPaused.toggle()
            state.playing = !userPaused
            if userPaused {
                state.preparing = false
            }
            updateNowPlaying()
        }
    }

    func nextSentence() {
        jumpRelative(delta: 1)
    }

    func prevSentence() {
        jumpRelative(delta: -1)
    }

    func setPlaybackSpeed(_ rate: Double) {
        let clamped = clampTtsRate(rate)
        currentSettings.rate = clamped
        if let player = audioPlayer {
            player.enableRate = true
            player.rate = Float(clamped)
        }
        state.rate = clamped
        updateNowPlaying()
    }

    func setSleepTimer(_ mode: String) {
        sleepTask?.cancel()
        sleepTask = nil
        chapterSleepOriginSection = nil

        if mode == "chapter" {
            chapterSleepOriginSection = state.section
            state.sleepMode = "chapter"
            state.sleepRemainingSec = nil
            return
        }

        guard let duration = sleepDurationSeconds(mode: mode) else {
            state.sleepMode = "off"
            state.sleepRemainingSec = nil
            return
        }

        state.sleepMode = mode
        state.sleepRemainingSec = duration
        let end = Date().addingTimeInterval(duration)
        sleepTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                let remaining = end.timeIntervalSinceNow
                if remaining <= 0 {
                    self.stop()
                    break
                }
                self.state.sleepRemainingSec = remaining
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    func changeVoice(voiceId: String, lang: String) {
        currentSettings.voiceId = voiceId
        currentSettings.lang = lang
        currentSettings.save()
        state.voiceId = voiceId
        if state.active, let bookId = state.bookId {
            restartAt(
                bookId: bookId,
                bookTitle: state.bookTitle,
                section: state.section,
                sentence: state.sentence
            )
        }
    }

    func previewVoice(voiceId: String, lang: String) {
        guard !state.active, !state.previewing else { return }
        previewSeq &+= 1
        let myPreviewSeq = previewSeq
        previewPlayer?.stop()
        previewPlayer = nil
        state.previewing = true
        state.error = nil

        Task { [weak self] in
            guard let self else { return }
            defer {
                if self.previewSeq == myPreviewSeq {
                    self.state.previewing = false
                }
            }
            do {
                let sample = previewSampleText(lang: lang)
                let dto = try await ReaderEngineHolder.shared.engine().ttsSynthesize(
                    text: sample,
                    voiceId: voiceId,
                    lang: lang,
                    rate: 1.0
                )
                guard self.previewSeq == myPreviewSeq, !self.state.active else { return }
                self.configureAudioSessionIfNeeded(active: true)
                self.previewPlayer?.stop()
                let url = URL(fileURLWithPath: dto.audioPath)
                let player = try AVAudioPlayer(contentsOf: url)
                player.enableRate = true
                player.rate = Float(clampTtsRate(self.currentSettings.rate))
                player.prepareToPlay()
                self.previewPlayer = player
                player.play()
            } catch {
                if self.previewSeq == myPreviewSeq {
                    self.state.error = L10n.string("tts_preview_failed")
                }
            }
        }
    }

    func stop(error: String? = nil) {
        sessionSeq &+= 1
        userPaused = false
        chapterSleepOriginSection = nil
        cancelPlaybackTasks()
        resumeAwaitingContinuation(with: false)
        audioPlayer?.stop()
        audioPlayer = nil
        previewPlayer?.stop()
        previewPlayer = nil
        sentencesBySection.removeAll()
        state = TtsPlaybackState(
            active: false,
            playing: false,
            bookId: nil,
            bookTitle: "",
            section: 0,
            sentence: 0,
            total: 0,
            preparing: false,
            currentText: "",
            voiceId: currentSettings.voiceId,
            rate: currentSettings.rate,
            sleepMode: "off",
            sleepRemainingSec: nil,
            autoFollow: true,
            previewing: false,
            error: error
        )
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        configureAudioSessionIfNeeded(active: false)
    }

    private func jumpRelative(delta: Int) {
        guard state.active, let bookId = state.bookId else { return }
        let curSec = state.section
        let curSent = state.sentence
        let sents = sentencesBySection[curSec] ?? []
        guard !sents.isEmpty else { return }

        var targetSec = curSec
        var targetSent = curSent + delta
        if targetSent < 0 {
            if curSec > 0 {
                if let prevSents = sentencesBySection[curSec - 1], !prevSents.isEmpty {
                    targetSec = curSec - 1
                    targetSent = prevSents.count - 1
                } else {
                    let capturedSeq = sessionSeq
                    let title = state.bookTitle
                    Task { [weak self] in
                        guard let self else { return }
                        var probeSec = curSec - 1
                        while probeSec >= 0 {
                            guard self.sessionSeq == capturedSeq, self.state.active else { return }
                            if let loaded = try? await self.loadSectionSentences(bookId: bookId, section: probeSec),
                               !loaded.isEmpty
                            {
                                guard self.sessionSeq == capturedSeq, self.state.active else { return }
                                self.restartAt(
                                    bookId: bookId,
                                    bookTitle: title,
                                    section: probeSec,
                                    sentence: loaded.count - 1
                                )
                                return
                            }
                            probeSec -= 1
                        }
                    }
                    return
                }
            } else {
                targetSent = 0
            }
        } else if targetSent >= sents.count {
            targetSec = curSec + 1
            targetSent = 0
        }

        restartAt(bookId: bookId, bookTitle: state.bookTitle, section: targetSec, sentence: targetSent)
    }

    private func restartAt(bookId: String, bookTitle: String, section: Int, sentence: Int) {
        sessionSeq &+= 1
        let mySeq = sessionSeq
        playbackTask?.cancel()
        playbackTask = nil
        resumeAwaitingContinuation(with: false)
        audioPlayer?.stop()
        audioPlayer = nil
        previewPlayer?.stop()
        previewPlayer = nil

        let settings = currentSettings

        playbackTask = Task { [weak self] in
            guard let self else { return }
            await self.runQueueLoop(
                seq: mySeq,
                bookId: bookId,
                bookTitle: bookTitle,
                startSection: max(0, section),
                initialSentenceOverride: max(0, sentence),
                settings: settings,
                visibleSnippet: nil
            )
        }
    }

    private func cancelPlaybackTasks() {
        playbackTask?.cancel()
        playbackTask = nil
        sleepTask?.cancel()
        sleepTask = nil
        artworkLoadTask?.cancel()
        artworkLoadTask = nil
    }

    private func loadSectionSentences(bookId: String, section: Int) async throws -> [String] {
        if let cached = sentencesBySection[section] {
            return cached
        }
        let fetched = try await ReaderEngineHolder.shared.engine().ttsSectionSentences(
            bookId: bookId,
            sectionIndex: UInt32(section)
        )
        sentencesBySection[section] = fetched
        for key in Array(sentencesBySection.keys) where abs(key - section) > 2 {
            sentencesBySection.removeValue(forKey: key)
        }
        return fetched
    }

    private func runQueueLoop(
        seq: UInt64,
        bookId: String,
        bookTitle: String,
        startSection: Int,
        initialSentenceOverride: Int? = nil,
        settings: TtsUserSettings,
        visibleSnippet: String?
    ) async {
        let engine: ReaderEngine
        do {
            engine = try ReaderEngineHolder.shared.engine()
        } catch {
            stop(error: error.localizedDescription)
            return
        }

        var sec = startSection
        var firstLoop = true
        var consecutiveFailures = 0

        while !Task.isCancelled, seq == sessionSeq {
            let sents: [String]
            do {
                sents = try await loadSectionSentences(bookId: bookId, section: sec)
            } catch {
                // End of book or invalid section
                if firstLoop {
                    state.error = error.localizedDescription
                }
                break
            }
            if sents.isEmpty {
                sec += 1
                if sec > startSection + 32 { break }
                continue
            }

            if state.sleepMode == "chapter",
               let origin = chapterSleepOriginSection,
               sec != origin
            {
                stop()
                return
            }

            let startIdx: Int
            if firstLoop {
                if let explicit = initialSentenceOverride {
                    startIdx = min(explicit, sents.count - 1)
                } else {
                    startIdx = findStartingSentenceIndex(sentences: sents, visibleSnippet: visibleSnippet)
                }
                firstLoop = false
            } else {
                startIdx = 0
            }

            // Prefetch dictionary of Task<TtsAudioDto, Error>
            var prefetch: [Int: Task<TtsAudioDto, Error>] = [:]
            func ensurePrefetched(_ fromIdx: Int) {
                let endIdx = min(sents.count - 1, fromIdx + maxAhead)
                guard fromIdx <= endIdx else { return }
                for idx in fromIdx...endIdx where prefetch[idx] == nil {
                    let sentenceText = sents[idx]
                    prefetch[idx] = Task.detached(priority: .utility) {
                        try await engine.ttsSynthesize(
                            text: sentenceText,
                            voiceId: settings.voiceId,
                            lang: settings.lang,
                            rate: 1.0
                        )
                    }
                }
            }

            for sentIdx in startIdx..<sents.count {
                if Task.isCancelled || seq != sessionSeq { return }

                while userPaused && !Task.isCancelled && seq == sessionSeq {
                    try? await Task.sleep(nanoseconds: 150_000_000)
                }
                if Task.isCancelled || seq != sessionSeq { return }

                ensurePrefetched(sentIdx)
                let text = sents[sentIdx]
                state.section = sec
                state.sentence = sentIdx
                state.total = sents.count
                state.currentText = text
                state.preparing = true
                updateNowPlaying()

                var synthesized: TtsAudioDto?
                while synthesized == nil && !Task.isCancelled && seq == sessionSeq {
                    while userPaused && !Task.isCancelled && seq == sessionSeq {
                        try? await Task.sleep(nanoseconds: 150_000_000)
                    }
                    if Task.isCancelled || seq != sessionSeq { return }
                    state.preparing = true
                    do {
                        if let task = prefetch[sentIdx] {
                            synthesized = try await task.value
                        } else {
                            synthesized = try await engine.ttsSynthesize(
                                text: text,
                                voiceId: settings.voiceId,
                                lang: settings.lang,
                                rate: 1.0
                            )
                        }
                        consecutiveFailures = 0
                    } catch {
                        prefetch[sentIdx] = nil
                        consecutiveFailures += 1
                        if consecutiveFailures >= maxConsecutiveFailures {
                            stop(error: L10n.string("tts_synth_failed"))
                            return
                        }
                        let backoffIdx = min(consecutiveFailures - 1, retryBackoffSec.count - 1)
                        try? await Task.sleep(nanoseconds: UInt64(retryBackoffSec[backoffIdx] * 1_000_000_000))
                    }
                }
                prefetch[sentIdx] = nil

                while userPaused && !Task.isCancelled && seq == sessionSeq {
                    try? await Task.sleep(nanoseconds: 150_000_000)
                }
                guard let dto = synthesized, !Task.isCancelled, seq == sessionSeq else { return }

                // Best-effort prefetch of first sentence of next section near chapter tail
                if sentIdx >= max(0, sents.count - 3) && sentencesBySection[sec + 1] == nil {
                    let nextSec = sec + 1
                    Task.detached(priority: .utility) { [weak self] in
                        _ = try? await self?.loadSectionSentences(bookId: bookId, section: nextSec)
                    }
                }

                let finished = await playSingleFile(
                    dto: dto,
                    seq: seq,
                    section: sec,
                    sentence: sentIdx,
                    total: sents.count
                )
                if !finished {
                    // Either interrupted/stopped or jumped
                    if Task.isCancelled || seq != sessionSeq { return }
                }
            }
            sec += 1
        }

        if seq == sessionSeq {
            stop()
        }
    }

    private func playSingleFile(
        dto: TtsAudioDto,
        seq: UInt64,
        section: Int,
        sentence: Int,
        total: Int
    ) async -> Bool {
        guard seq == sessionSeq, !Task.isCancelled else { return false }
        let url = URL(fileURLWithPath: dto.audioPath)
        do {
            let player = try AVAudioPlayer(contentsOf: url)
            guard seq == sessionSeq, !Task.isCancelled else { return false }
            audioPlayer?.stop()
            player.delegate = self
            player.enableRate = true
            player.rate = Float(clampTtsRate(currentSettings.rate))
            player.prepareToPlay()
            audioPlayer = player
            currentPlayingSection = section
            currentPlayingSentence = sentence
            currentPlayingTotal = total
            state.preparing = false
            state.playing = !userPaused
            updateNowPlaying()

            if userPaused {
                while userPaused && seq == sessionSeq && !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 150_000_000)
                }
                guard seq == sessionSeq, !Task.isCancelled else { return false }
            }

            player.play()
            state.playing = true
            updateNowPlaying()

            return await withCheckedContinuation { continuation in
                self.awaitingAudioEnd = continuation
            }
        } catch {
            state.error = L10n.string("tts_playback_failed")
            return false
        }
    }

    private func resumeAwaitingContinuation(with finished: Bool) {
        if let cont = awaitingAudioEnd {
            awaitingAudioEnd = nil
            cont.resume(returning: finished)
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            if self.audioPlayer === player {
                self.audioPlayer = nil
                self.resumeAwaitingContinuation(with: flag)
            }
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            if self.audioPlayer === player {
                self.audioPlayer = nil
                self.resumeAwaitingContinuation(with: false)
            }
        }
    }

    private func configureAudioSessionIfNeeded(active: Bool) {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        do {
            if active {
                // `.playback` automatically routes to speaker, wired headphones, and Bluetooth A2DP;
                // passing `.allowBluetooth` with `.playback` throws paramErr (-50) on iOS.
                try session.setCategory(.playback, mode: .spokenAudio, options: [])
                try session.setActive(true)
            } else {
                try session.setActive(false, options: .notifyOthersOnDeactivation)
            }
        } catch {
            // Best-effort
        }
        #endif
    }

    private func observeAudioSessionInterruptions() {
        #if os(iOS)
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self,
                  let info = notification.userInfo,
                  let typeVal = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: typeVal)
            else { return }
            Task { @MainActor in
                switch type {
                case .began:
                    self.audioPlayer?.pause()
                    self.state.playing = false
                    self.updateNowPlaying()
                case .ended:
                    let optsVal = (info[AVAudioSessionInterruptionOptionKey] as? UInt) ?? 0
                    let opts = AVAudioSession.InterruptionOptions(rawValue: optsVal)
                    if opts.contains(.shouldResume), !self.userPaused, let player = self.audioPlayer {
                        self.configureAudioSessionIfNeeded(active: true)
                        player.play()
                        self.state.playing = true
                        self.updateNowPlaying()
                    }
                @unknown default:
                    break
                }
            }
        }

        // Pause playback when headphones/Bluetooth audio output disconnects (matching Android becoming-noisy).
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self,
                  let info = notification.userInfo,
                  let reasonVal = info[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: reasonVal),
                  reason == .oldDeviceUnavailable
            else { return }
            Task { @MainActor in
                if self.state.active && self.state.playing {
                    self.userPaused = true
                    self.audioPlayer?.pause()
                    self.state.playing = false
                    self.updateNowPlaying()
                }
            }
        }
        #endif
    }

    private func setupRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let self, self.state.active, !self.state.playing else { return }
                self.togglePause()
            }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let self, self.state.active, self.state.playing else { return }
                self.togglePause()
            }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                self?.togglePause()
            }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                self?.nextSentence()
            }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                self?.prevSentence()
            }
            return .success
        }
    }

    private func loadBookArtworkIfNeeded(bookId: String, bookTitle: String) {
        if currentArtworkBookId == bookId && currentArtwork != nil {
            return
        }
        currentArtwork = nil
        currentArtworkBookId = bookId
        artworkLoadTask?.cancel()
        artworkLoadTask = Task { [weak self] in
            guard let self else { return }
            let coverPath: String? = (try? await ReaderEngineHolder.shared.engine().getBook(bookId: bookId))?.coverPath
            guard !Task.isCancelled else { return }
            let artwork: MPMediaItemArtwork? = await Task.detached(priority: .userInitiated) {
                Self.buildPlatformArtwork(coverPath: coverPath, bookTitle: bookTitle)
            }.value
            guard !Task.isCancelled else { return }
            guard self.state.active, self.state.bookId == bookId else { return }
            self.currentArtwork = artwork
            self.currentArtworkBookId = bookId
            self.updateNowPlaying()
        }
    }

    private nonisolated static func buildPlatformArtwork(coverPath: String?, bookTitle: String) -> MPMediaItemArtwork? {
        #if canImport(UIKit)
        let image: UIImage
        if let path = coverPath, !path.isEmpty, let loaded = UIImage(contentsOfFile: path) {
            image = scaledUIImage(loaded, maxSide: 600)
        } else {
            image = renderFallbackCoverUIImage(title: bookTitle)
        }
        return MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        #elseif canImport(AppKit)
        let image: NSImage
        if let path = coverPath, !path.isEmpty, let loaded = NSImage(contentsOfFile: path) {
            image = scaledNSImage(loaded, maxSide: 600)
        } else {
            image = renderFallbackCoverNSImage(title: bookTitle)
        }
        return MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        #else
        return nil
        #endif
    }

    #if canImport(UIKit)
    private nonisolated static func scaledUIImage(_ source: UIImage, maxSide: CGFloat) -> UIImage {
        let size = source.size
        guard size.width > 0 && size.height > 0 else { return source }
        let maxDim = max(size.width, size.height)
        guard maxDim > maxSide else { return source }
        let scale = maxSide / maxDim
        let target = CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        let renderer = UIGraphicsImageRenderer(size: target)
        return renderer.image { _ in
            source.draw(in: CGRect(origin: .zero, size: target))
        }
    }

    private nonisolated static func renderFallbackCoverUIImage(title: String) -> UIImage {
        let size = CGSize(width: 512, height: 512)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { ctx in
            let cg = ctx.cgContext
            let colors = [
                UIColor(red: 0.24, green: 0.27, blue: 0.34, alpha: 1.0).cgColor,
                UIColor(red: 0.14, green: 0.16, blue: 0.22, alpha: 1.0).cgColor,
            ] as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
                cg.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
            }
            let displayTitle = title.isEmpty ? "Reader" : title
            let style = NSMutableParagraphStyle()
            style.alignment = .center
            style.lineBreakMode = .byTruncatingTail
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 44, weight: .semibold),
                .foregroundColor: UIColor.white.withAlphaComponent(0.92),
                .paragraphStyle: style,
            ]
            let insetRect = CGRect(x: 48, y: 156, width: size.width - 96, height: 220)
            (displayTitle as NSString).draw(with: insetRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attrs, context: nil)
        }
    }
    #elseif canImport(AppKit)
    private nonisolated static func scaledNSImage(_ source: NSImage, maxSide: CGFloat) -> NSImage {
        let size = source.size
        guard size.width > 0 && size.height > 0 else { return source }
        let maxDim = max(size.width, size.height)
        guard maxDim > maxSide else { return source }
        let scale = maxSide / maxDim
        let width = max(1, Int((size.width * scale).rounded()))
        let height = max(1, Int((size.height * scale).rounded()))
        let target = NSSize(width: width, height: height)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ), let ctx = NSGraphicsContext(bitmapImageRep: rep) else {
            return source
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        source.draw(in: NSRect(origin: .zero, size: target), from: .zero, operation: .copy, fraction: 1.0)
        NSGraphicsContext.restoreGraphicsState()
        let img = NSImage(size: target)
        img.addRepresentation(rep)
        return img
    }

    private nonisolated static func renderFallbackCoverNSImage(title: String) -> NSImage {
        let width = 512
        let height = 512
        let size = NSSize(width: width, height: height)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ), let ctx = NSGraphicsContext(bitmapImageRep: rep) else {
            return NSImage(size: size)
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        let rect = NSRect(origin: .zero, size: size)
        let gradient = NSGradient(
            starting: NSColor(calibratedRed: 0.24, green: 0.27, blue: 0.34, alpha: 1.0),
            ending: NSColor(calibratedRed: 0.14, green: 0.16, blue: 0.22, alpha: 1.0)
        )
        gradient?.draw(in: rect, angle: -45)
        let displayTitle = title.isEmpty ? "Reader" : title
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 44, weight: .semibold),
            .foregroundColor: NSColor.white.withAlphaComponent(0.92),
            .paragraphStyle: style,
        ]
        let insetRect = NSRect(x: 48, y: 156, width: size.width - 96, height: 200)
        (displayTitle as NSString).draw(with: insetRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attrs)
        NSGraphicsContext.restoreGraphicsState()
        let img = NSImage(size: size)
        img.addRepresentation(rep)
        return img
    }
    #endif

    private func updateNowPlaying() {
        guard state.active else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: state.bookTitle.isEmpty ? "Reader" : state.bookTitle,
            MPMediaItemPropertyArtist: state.currentText.isEmpty ? L10n.string("tts_panel_title") : state.currentText,
            MPMediaItemPropertyAlbumTitle: state.bookTitle.isEmpty ? "Reader" : state.bookTitle,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyPlaybackRate: state.playing ? currentSettings.rate : 0.0,
        ]
        if let artwork = currentArtwork, currentArtworkBookId == state.bookId {
            info[MPMediaItemPropertyArtwork] = artwork
        }
        if let player = audioPlayer {
            info[MPMediaItemPropertyPlaybackDuration] = player.duration
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = player.currentTime
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}
