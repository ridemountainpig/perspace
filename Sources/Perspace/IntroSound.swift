import AVFoundation
import Foundation

/// Background music for the intro animation. The audio files are synthesized by scripts/make-sounds.swift and live in Resources/Sounds:
/// a ~13-second ambient piece that follows the scenes (one version each for 3 and 4 desktops), plus a short ending used when skipping.
/// The music starts with the animation and stays aligned to its timeline.
final class IntroSound {
    private static let enabledKey = "introSoundEnabled"

    /// The "開場動畫音效" (intro animation sound) toggle in Settings; on by default
    static var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    /// Overall volume: the intro music should be gentle, not startling
    private let volume: Float = 0.75
    private var music: AVAudioPlayer?
    private var ending: AVAudioPlayer?
    private var started = false
    private var skipped = false
    private var endingPlayed = false
    private var lastTime = 0.0

    init(deskCount: Int) {
        music = Self.player("intro-music-\(min(4, max(3, deskCount)))")
        ending = Self.player("intro-end")
    }

    /// Packaged builds read from the app's Resources/Sounds; running directly (swift run, Xcode) reads the project's files
    private static func player(_ name: String) -> AVAudioPlayer? {
        var url = Bundle.main.url(forResource: name, withExtension: "m4a", subdirectory: "Sounds")
        #if DEBUG
        if url == nil {
            // Look next to the sources rather than in the working directory, which differs under Xcode or when launched from elsewhere.
            // Debug only, so release binaries don't embed the build machine's source path.
            let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent()
            let local = project.appendingPathComponent("Resources/Sounds/\(name).m4a")
            if FileManager.default.fileExists(atPath: local.path) { url = local }
        }
        #endif
        guard let url else {
            NSLog("Perspace: intro sound %@ not found", name)
            return nil
        }
        guard let player = try? AVAudioPlayer(contentsOf: url) else { return nil }
        player.prepareToPlay()
        return player
    }

    /// Called every frame; t is the animation time.
    /// - On the first call, start playing from t
    /// - If time jumps a lot (a segment skipped under Reduce Motion), seek the music to the same position to stay aligned
    /// - When Skip is pressed, fade the music out and play the ending at the hand-off moment
    func update(time t: Double, skipping: Bool) {
        defer { lastTime = t }
        guard let music else { return }
        if !started {
            started = true
            music.currentTime = max(0, t)
            music.volume = volume
            music.play()
            return
        }
        if skipping {
            if !skipped {
                skipped = true
                music.setVolume(0, fadeDuration: 0.4)
            }
            if !endingPlayed, t >= IntroController.T.handoff, let ending {
                endingPlayed = true
                ending.volume = volume
                ending.play()
            }
            return
        }
        if t - lastTime > 0.25, t < music.duration {
            music.currentTime = t
        }
    }

    /// Animation finished: let any ringing tail fade out before stopping, rather than cutting it off
    func finish() {
        let players = [music, ending].compactMap { $0 }
        for player in players where player.isPlaying {
            player.setVolume(0, fadeDuration: 0.8)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
            for player in players { player.stop() }
        }
    }
}
