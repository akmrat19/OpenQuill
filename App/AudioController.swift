import AVFoundation
import NotebookCore

/// Records and plays audio. Views that show time observe this directly, so a running clock never
/// causes the page itself to update.
@MainActor
final class AudioController: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published private(set) var recordingSince: Date?
    @Published private(set) var playing: Recording?
    @Published private(set) var isPaused = true
    @Published private(set) var time: TimeInterval = 0

    var onTick: ((TimeInterval) -> Void)?
    var onRecorded: ((URL, Date, TimeInterval) -> Void)?
    var onError: ((String) -> Void)?

    private var recorder: AVAudioRecorder?
    private var player: AVAudioPlayer?
    private var timer: Timer?

    override init() {
        super.init()
        NotificationCenter.default.addObserver(
            self, selector: #selector(interrupted), name: AVAudioSession.interruptionNotification, object: nil)
    }

    // MARK: Recording

    func startRecording() async {
        guard recorder == nil else { return }
        closePlayer()
        guard await AVAudioApplication.requestRecordPermission() else {
            onError?("Allow microphone access in Settings › OpenQuill to record audio.")
            return
        }
        guard recorder == nil else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
            try session.setActive(true)
            let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).m4a")
            let new = try AVAudioRecorder(url: url, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100,
                AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64_000,
            ])
            guard new.record() else { throw CocoaError(.fileWriteUnknown) }
            recorder = new
            recordingSince = Date()
        } catch {
            onError?("Recording could not start. \(error.localizedDescription)")
        }
    }

    func stopRecording() {
        guard let recorder, let start = recordingSince else { return }
        let duration = max(recorder.currentTime, 0)
        // After an interruption the recorder reports zero, so fall back to the clock.
        let length = duration > 0 ? duration : Date().timeIntervalSince(start)
        recorder.stop()
        self.recorder = nil
        recordingSince = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        onRecorded?(recorder.url, start, length)
    }

    // MARK: Playback

    func open(_ recording: Recording, at url: URL) {
        stopRecording()
        closePlayer()
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback)
            try AVAudioSession.sharedInstance().setActive(true)
            let new = try AVAudioPlayer(contentsOf: url)
            new.delegate = self
            player = new
            playing = recording
            togglePlayback()
        } catch {
            onError?("This recording could not be played. \(error.localizedDescription)")
        }
    }

    func togglePlayback() {
        guard let player else { return }
        if player.isPlaying {
            player.pause()
            timer?.invalidate()
            isPaused = true
        } else if player.play() {
            isPaused = false
            timer?.invalidate()
            timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
        }
    }

    func seek(to target: TimeInterval) {
        guard let player else { return }
        player.currentTime = min(max(target, 0), max(player.duration - 0.05, 0))
        tick()
    }

    func closePlayer() {
        timer?.invalidate()
        timer = nil
        player?.stop()
        player = nil
        playing = nil
        isPaused = true
        time = 0
    }

    private func tick() {
        guard let player else { return }
        time = player.currentTime
        onTick?(time)
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        DispatchQueue.main.async {
            self.timer?.invalidate()
            self.isPaused = true
            self.tick()
        }
    }

    /// A phone call or another app has taken the microphone or speaker.
    @objc nonisolated private func interrupted(_ note: Notification) {
        let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
        guard type == AVAudioSession.InterruptionType.began.rawValue else { return }
        DispatchQueue.main.async {
            self.stopRecording()
            self.timer?.invalidate()
            self.isPaused = true
        }
    }
}
