import AudioToolbox
import AVFoundation
import Foundation
import UIKit

/// In-app playback: previews, the alarm that comes back when the challenge is left idle,
/// and the alarm that keeps ringing from the background after it was stopped without
/// the challenge. Uses the playback category so it ignores the silent switch.
@MainActor
final class AlarmAudioPlayer: NSObject, ObservableObject, AVAudioPlayerDelegate {
    static let shared = AlarmAudioPlayer()

    @Published private(set) var playingFile: String?
    private var player: AVAudioPlayer?
    private var isRinging = false
    private var lastRingAttempt = Date.distantPast
    /// Keeps the ring from the background going (see `ringInBackground`).
    private var backgroundRing: Task<Void, Never>?
    private var backgroundRingEnd = Date.distantPast
    private let volume = SystemVolume()

    /// A preview: plays once, at the volume that is set.
    func play(_ file: String) {
        stop()
        start(file, loops: false, mixesWithOthers: false)
    }

    /// The alarm: loops at full volume until `stop()`. Meant to be called over and over:
    /// if something stopped it (another alarm, a call), it starts again.
    func ring(_ file: String) {
        // From the background only `ringInBackground` can start playing, and while it
        // rings it goes on until the app is back on screen.
        guard backgroundRing == nil, UIApplication.shared.applicationState != .background else { return }
        if isRinging, playingFile == file, player?.isPlaying == true { return }
        let now = Date()
        guard now.timeIntervalSince(lastRingAttempt) >= 1 else { return }
        lastRingAttempt = now
        player?.stop()
        player = nil
        playingFile = nil
        isRinging = true
        start(file, loops: true, mixesWithOthers: false)
        volume.holdAtMaximum()
    }

    /// The alarm, from the background, once it was stopped without the challenge or the
    /// challenge was left: loops at full volume (on the iPhone's speaker, when iOS lets
    /// the volume be raised from the background) and vibrates, until `stop()`, until
    /// `duration` passes or until `isNeeded` returns false. Calling it again while it
    /// rings only gives it `duration` more.
    ///
    /// It needs the `audio` background mode and a session that mixes with other audio:
    /// iOS refuses to activate any other kind from the background. If iOS refuses anyway,
    /// the urgent notifications and the re-rings scheduled in iOS still come.
    func ringInBackground(_ file: String, for duration: TimeInterval, while isNeeded: @escaping @MainActor () -> Bool) {
        let end = Date().addingTimeInterval(duration)
        if backgroundRing != nil, playingFile == file {
            backgroundRingEnd = max(backgroundRingEnd, end)
            return
        }
        stop()
        guard start(file, loops: true, mixesWithOthers: true) else { return }
        isRinging = true
        backgroundRingEnd = end
        volume.holdAtMaximum()
        backgroundRing = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                guard Date() < self.backgroundRingEnd, isNeeded() else {
                    self.stop()
                    return
                }
                self.keepRingingInBackground()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    /// The app is back on screen: the challenge takes over from the ring in the background.
    func stopBackgroundRing() {
        guard backgroundRing != nil else { return }
        stop()
    }

    func stop() {
        backgroundRing?.cancel()
        backgroundRing = nil
        isRinging = false
        volume.release()
        guard let player else { return }
        player.stop()
        self.player = nil
        playingFile = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// Vibrates and, if another alarm or a call interrupted the sound, plays it again
    /// once nothing else is playing.
    private func keepRingingInBackground() {
        AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
        guard let player, !player.isPlaying else { return }
        let session = AVAudioSession.sharedInstance()
        guard !session.isOtherAudioPlaying else { return }
        try? session.setActive(true)
        player.play()
    }

    /// False if the audio could not even be set up.
    @discardableResult
    private func start(_ file: String, loops: Bool, mixesWithOthers: Bool) -> Bool {
        guard let url = Bundle.main.url(forResource: file, withExtension: nil) else { return false }
        do {
            let session = AVAudioSession.sharedInstance()
            let options: AVAudioSession.CategoryOptions = mixesWithOthers ? [.mixWithOthers] : []
            try session.setCategory(.playback, mode: .default, options: options)
            try session.setActive(true)
            let player = try AVAudioPlayer(contentsOf: url)
            player.numberOfLoops = loops ? -1 : 0
            player.delegate = self
            player.prepareToPlay()
            player.play()
            self.player = player
            playingFile = file
            return true
        } catch {
            player = nil
            playingFile = nil
            return false
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let finished = ObjectIdentifier(player)
        Task { @MainActor in
            // Only the player that finished: the alarm may have started since.
            if let current = self.player, ObjectIdentifier(current) == finished {
                self.stop()
            }
        }
    }
}
