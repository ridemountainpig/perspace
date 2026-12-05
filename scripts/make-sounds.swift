// Generates the intro animation's background music (fully synthesized in code; no prerecorded sound effects or music samples).
// Usage: swiftc -O scripts/make-sounds.swift -o /tmp/make-sounds && /tmp/make-sounds
//        (run from the project root; writes AAC .m4a files to Resources/Sounds/ via afconvert)
//
// A ~13-second ambient piece that follows the scenes: warm sustained chords (pad) underneath, felt-piano notes on top, reverb overall.
// Timings match IntroController.T in Intro.swift:
//   0     clear the desktop: fade in
//   0.6   zoom out to Mission Control: sound gradually opens up
//   2.05+ workspaces drop in one by one: rising piano notes (one every 0.4 s)
//   4.2   push into a desktop: chord change    5.4 switch desktops: one piano note
//   6.4   reboot: sink and darken              7.7 workspaces return: open back up
//   8.3   ⌥ Space: two very soft high notes
//   9.8   become the icon: crescendo           10.1 icon appears: arpeggio resolving to the tonic
//   11.1  hand off to onboarding: slow fade out
import Foundation

let sampleRate = 44_100.0

enum T {
    static let zoomOut = 0.6
    static let drops = 2.0
    static let dropGap = 0.4
    static let pushIn = 4.2
    static let swipe = 5.4
    static let reboot = 6.4
    static let redrop = 8.5
    static let hotkey = 9.4
    static let morph = 10.9
    static let icon = 11.4
    static let handoff = 12.9
}

// MARK: - Utilities

struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
var rng = SplitMix64(state: 20_261_115)
func noise() -> Double { Double.random(in: -1...1, using: &rng) }

func midi(_ m: Double) -> Double { 440 * pow(2, (m - 69) / 12) }

func smoothstep(_ x: Double) -> Double { let x = min(1, max(0, x)); return x * x * (3 - 2 * x) }

/// Automation curve interpolated between keyframes (smooth transition between points)
struct Automation {
    let keys: [(Double, Double)]
    func value(_ t: Double) -> Double {
        guard let first = keys.first, let last = keys.last else { return 0 }
        if t <= first.0 { return first.1 }
        if t >= last.0 { return last.1 }
        for i in 1..<keys.count where t <= keys[i].0 {
            let (t0, v0) = keys[i - 1], (t1, v1) = keys[i]
            return v0 + (v1 - v0) * smoothstep((t - t0) / (t1 - t0))
        }
        return last.1
    }
}

struct Biquad {
    var b0 = 0.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0
    var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0
    mutating func lowpass(_ f: Double, q: Double = 0.6) {
        let w = 2 * .pi * min(f, sampleRate * 0.45) / sampleRate
        let alpha = sin(w) / (2 * q), c = cos(w), a0 = 1 + alpha
        b0 = (1 - c) / 2 / a0; b1 = (1 - c) / a0; b2 = b0; a1 = -2 * c / a0; a2 = (1 - alpha) / a0
    }
    mutating func bandpass(_ f: Double, q: Double) {
        let w = 2 * .pi * min(f, sampleRate * 0.45) / sampleRate
        let alpha = sin(w) / (2 * q), c = cos(w), a0 = 1 + alpha
        b0 = alpha / a0; b1 = 0; b2 = -alpha / a0; a1 = -2 * c / a0; a2 = (1 - alpha) / a0
    }
    mutating func run(_ x: Double) -> Double {
        let y = b0 * x + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
        x2 = x1; x1 = x; y2 = y1; y1 = y
        return y
    }
}

/// Band-limited sawtooth wavetable (for the warm pad); table lookup is much faster than computing lots of sin per sample
let tableSize = 4096
let sawTable: [Double] = (0..<tableSize).map { i in
    let x = Double(i) / Double(tableSize)
    var v = 0.0
    for k in 1...20 { v += sin(2 * .pi * Double(k) * x) / Double(k) * (k > 12 ? 0.5 : 1) }
    return v * 0.55
}
func saw(_ phase: Double) -> Double {
    let p = phase - floor(phase)
    let x = p * Double(tableSize)
    let i = Int(x) % tableSize
    let frac = x - floor(x)
    return sawTable[i] * (1 - frac) + sawTable[(i + 1) % tableSize] * frac
}

/// Simple feedback-delay-network reverb: four delay lines with low-pass filters in the feedback path for a soft tail
struct Reverb {
    var lines: [[Double]]
    var index = [0, 0, 0, 0]
    var damp = [0.0, 0.0, 0.0, 0.0]
    let feedback: Double
    init(feedback: Double) {
        self.feedback = feedback
        lines = [2477, 2803, 3121, 3469].map { Array(repeating: 0, count: $0) }
    }
    mutating func process(_ l: Double, _ r: Double) -> (Double, Double) {
        var outs = [0.0, 0.0, 0.0, 0.0]
        for i in 0..<4 {
            outs[i] = lines[i][index[i]]
            damp[i] += 0.3 * (outs[i] - damp[i])
        }
        let (a, b, c, d) = (damp[0], damp[1], damp[2], damp[3])
        let mixed = [a + b + c + d, a - b + c - d, a + b - c - d, a - b - c + d].map { $0 * 0.5 * feedback }
        let inputs = [l, r, l, r]
        for i in 0..<4 {
            lines[i][index[i]] = inputs[i] * 0.6 + mixed[i]
            index[i] = (index[i] + 1) % lines[i].count
        }
        return (outs[0] + outs[2] * 0.6, outs[1] + outs[3] * 0.6)
    }
}

// MARK: - Instruments

/// A sustained chord: three slightly detuned sawtooths per note (left, center, right), crossfading in and out
struct PadChord {
    let notes: [Double]
    let start: Double
    let end: Double
    let fadeIn: Double
    let fadeOut: Double
    var gain = 1.0
}

/// Felt-piano-like note: a few partials decaying independently, with fewer, faster-decaying high partials for a round tone
struct PianoNote {
    let note: Double
    let time: Double
    let velocity: Double
    var pan = 0.0
}

func renderPiano(_ n: PianoNote, into l: inout [Double], _ r: inout [Double]) {
    let f = midi(n.note)
    let start = Int(n.time * sampleRate)
    let length = Int(4.5 * sampleRate)
    let angle = (n.pan + 1) * .pi / 4
    let (gl, gr) = (cos(angle), sin(angle))
    // Higher notes decay faster; lower velocity sounds rounder (fewer high partials)
    let baseDecay = 2.2 * pow(440 / f, 0.35)
    var hammer = Biquad()
    hammer.lowpass(1800)
    for i in 0..<length where start + i < l.count {
        let t = Double(i) / sampleRate
        var v = 0.0
        for k in 1...6 {
            let kk = Double(k)
            let fk = f * kk * sqrt(1 + 0.0003 * kk * kk)
            guard fk < 9000 else { break }
            let gain = pow(1 / kk, 1.9 - 0.4 * n.velocity)
            let decay = baseDecay / (1 + 0.7 * (kk - 1))
            let attack = min(1, t / 0.006)
            v += gain * attack * exp(-t / decay) * sin(2 * .pi * fk * t)
        }
        // A very soft hammer noise
        if t < 0.015 { v += hammer.run(noise()) * 0.05 * (1 - t / 0.015) }
        v *= n.velocity * 0.22
        l[start + i] += v * gl
        r[start + i] += v * gr
    }
}

// MARK: - Arrangement

func compose(deskCount: Int) -> (left: [Double], right: [Double]) {
    let duration = 15.2
    let count = Int(duration * sampleRate)
    var padL = Array(repeating: 0.0, count: count)
    var padR = Array(repeating: 0.0, count: count)

    // Chord progression (D major: bright and warm)
    let chords: [PadChord] = [
        // Clear desktop, Mission Control, workspaces dropping: open voicing of Dmaj9
        PadChord(notes: [50, 57, 64, 66], start: 0, end: T.pushIn + 0.5, fadeIn: 1.4, fadeOut: 0.9),
        // Push in, switch desktops: Bm7
        PadChord(notes: [47, 54, 57, 62], start: T.pushIn - 0.3, end: T.reboot + 0.4, fadeIn: 0.9, fadeOut: 0.6),
        // Reboot: only a very low D, like the screen going dark
        PadChord(notes: [38, 45], start: T.reboot, end: T.redrop + 0.3, fadeIn: 0.4, fadeOut: 0.6, gain: 0.7),
        // Workspaces return: Gmaj9
        PadChord(notes: [43, 50, 54, 57, 59], start: T.redrop - 0.2, end: T.morph + 0.4, fadeIn: 0.7, fadeOut: 0.6),
        // Crescendo before becoming the icon: Asus4
        PadChord(notes: [45, 50, 52, 57, 62], start: T.morph - 0.2, end: T.icon + 0.25, fadeIn: 0.5, fadeOut: 0.35),
        // Icon appears: resolve to Dmaj9, fading out slowly
        PadChord(notes: [38, 45, 54, 61, 64], start: T.icon - 0.1, end: duration, fadeIn: 0.3, fadeOut: 2.6, gain: 1.05),
    ]

    for chord in chords {
        let s = Int(chord.start * sampleRate)
        let e = min(count, Int(chord.end * sampleRate))
        for note in chord.notes {
            let f = midi(note)
            // Keep the bass quieter so it doesn't get muddy
            let weight = (note < 45 ? 0.55 : 1.0) * chord.gain / Double(chord.notes.count).squareRoot()
            let detune = [-0.0042, 0, 0.0045] // about ±7 cents, for a wider sound
            var phases = [Double.random(in: 0..<1, using: &rng), Double.random(in: 0..<1, using: &rng), Double.random(in: 0..<1, using: &rng)]
            for i in s..<e {
                let t = Double(i) / sampleRate
                let local = t - chord.start
                let fadeIn = smoothstep(local / chord.fadeIn)
                let fadeOut = smoothstep((chord.end - t) / chord.fadeOut)
                let env = fadeIn * fadeOut * weight
                for j in 0..<3 {
                    phases[j] += f * (1 + detune[j]) / sampleRate
                }
                // Sawtooth plus a little sine: warm, not harsh
                let c = saw(phases[1]) * 0.6 + sin(2 * .pi * phases[1]) * 0.4
                padL[i] += env * (saw(phases[0]) * 0.8 + c * 0.6)
                padR[i] += env * (saw(phases[2]) * 0.8 + c * 0.6)
            }
        }
    }

    // Pad filter: muffled at first, opens on zoom-out, closes on reboot, brightest when the icon appears
    let cutoff = Automation(keys: [
        (0, 380), (T.zoomOut, 600), (T.drops, 1700), (T.pushIn, 2000), (T.reboot, 1500), (T.reboot + 0.7, 280),
        (T.redrop, 400), (T.redrop + 0.5, 1700), (T.morph, 1900), (T.icon, 3200), (T.icon + 1.2, 2400), (duration, 700),
    ])
    var fl = Biquad(), fr = Biquad()
    for i in 0..<count {
        if i % 32 == 0 {
            let f = cutoff.value(Double(i) / sampleRate)
            fl.lowpass(f); fr.lowpass(f * 1.02)
        }
        padL[i] = fl.run(padL[i])
        padR[i] = fr.run(padR[i])
    }

    // Piano accents
    var pianoL = Array(repeating: 0.0, count: count)
    var pianoR = Array(repeating: 0.0, count: count)
    var notes: [PianoNote] = []
    // Workspaces dropping in: A, D, E, F#, left to right
    let dropNotes: [Double] = [69, 74, 76, 78]
    for i in 0..<deskCount {
        notes.append(PianoNote(note: dropNotes[i], time: T.drops + 0.05 + Double(i) * T.dropGap, velocity: 0.75,
                               pan: -0.45 + Double(i) * 0.3))
    }
    // Switch desktops: a B
    notes.append(PianoNote(note: 71, time: T.swipe + 0.05, velocity: 0.55, pan: 0.2))
    // Workspaces return: two notes, D and A
    notes.append(PianoNote(note: 74, time: T.redrop, velocity: 0.7, pan: -0.15))
    notes.append(PianoNote(note: 81, time: T.redrop + 0.12, velocity: 0.55, pan: 0.15))
    // ⌥ Space twice: very soft high notes
    notes.append(PianoNote(note: 83, time: T.hotkey + 0.4, velocity: 0.35, pan: -0.2))
    notes.append(PianoNote(note: 86, time: T.hotkey + 0.95, velocity: 0.4, pan: 0.2))
    // Icon appears: rising arpeggio
    for (i, n) in [74.0, 78, 81, 85, 88].enumerated() {
        notes.append(PianoNote(note: n, time: T.icon + Double(i) * 0.09, velocity: 0.65 - Double(i) * 0.05,
                               pan: -0.4 + Double(i) * 0.2))
    }
    // Hand-off: one last very soft high note
    notes.append(PianoNote(note: 90, time: T.handoff + 0.2, velocity: 0.3, pan: 0.3))
    for n in notes { renderPiano(n, into: &pianoL, &pianoR) }

    // Air: very faint filtered noise during the zoom-out and hand-off
    var airL = Array(repeating: 0.0, count: count)
    var airR = Array(repeating: 0.0, count: count)
    for (start, length, f0, f1) in [(T.zoomOut - 0.1, 1.4, 2600.0, 700.0), (T.handoff - 0.1, 1.2, 700.0, 3000.0)] {
        var bl = Biquad(), br = Biquad()
        let s = Int(start * sampleRate), n = Int(length * sampleRate)
        for i in 0..<n where s + i < count {
            let x = Double(i) / Double(n)
            if i % 32 == 0 { let f = f0 * pow(f1 / f0, x); bl.bandpass(f, q: 0.9); br.bandpass(f * 1.05, q: 0.9) }
            let env = sin(.pi * x) * sin(.pi * x) * 0.05
            airL[s + i] += bl.run(noise()) * env
            airR[s + i] += br.run(noise()) * env
        }
    }

    // Overall volume: fade in, duck during the reboot, fade out at the end
    let master = Automation(keys: [
        (0, 0), (1.0, 0.85), (T.drops, 1), (T.reboot, 1), (T.reboot + 0.6, 0.45), (T.redrop - 0.1, 0.45),
        (T.redrop + 0.3, 1), (T.icon, 1.05), (T.handoff + 0.3, 0.9), (duration - 0.2, 0), (duration, 0),
    ])

    // Mix and add reverb
    var reverb = Reverb(feedback: 0.84)
    var outL = Array(repeating: 0.0, count: count)
    var outR = Array(repeating: 0.0, count: count)
    for i in 0..<count {
        let dryL = padL[i] * 0.55 + pianoL[i] + airL[i]
        let dryR = padR[i] * 0.55 + pianoR[i] + airR[i]
        let (wl, wr) = reverb.process(padL[i] * 0.25 + pianoL[i] * 0.9, padR[i] * 0.25 + pianoR[i] * 0.9)
        let m = master.value(Double(i) / sampleRate)
        outL[i] = (dryL + wl * 0.32) * m
        outR[i] = (dryR + wr * 0.32) * m
    }
    return (outL, outR)
}

/// Ending used when skipping: a short Dmaj9 chord plus a high note
func composeEnding() -> (left: [Double], right: [Double]) {
    let count = Int(2.6 * sampleRate)
    var l = Array(repeating: 0.0, count: count)
    var r = Array(repeating: 0.0, count: count)
    for (i, n) in [62.0, 66, 69, 73, 76].enumerated() {
        renderPiano(PianoNote(note: n, time: Double(i) * 0.04, velocity: 0.5, pan: -0.3 + Double(i) * 0.15), into: &l, &r)
    }
    var reverb = Reverb(feedback: 0.82)
    for i in 0..<count {
        let (wl, wr) = reverb.process(l[i], r[i])
        let fade = min(1, Double(count - i) / (0.6 * sampleRate))
        l[i] = (l[i] + wl * 0.35) * fade
        r[i] = (r[i] + wr * 0.35) * fade
    }
    return (l, r)
}

// MARK: - Output

func normalize(_ l: inout [Double], _ r: inout [Double], peak: Double) {
    let m = max(l.map(abs).max() ?? 0, r.map(abs).max() ?? 0)
    guard m > 0 else { return }
    for i in l.indices { l[i] *= peak / m; r[i] *= peak / m }
}

func writeWav(_ name: String, _ l: [Double], _ r: [Double]) {
    var data = Data()
    func u32(_ v: UInt32) { var x = v.littleEndian; data.append(Data(bytes: &x, count: 4)) }
    func u16(_ v: UInt16) { var x = v.littleEndian; data.append(Data(bytes: &x, count: 2)) }
    let frames = UInt32(l.count)
    data.append("RIFF".data(using: .ascii)!); u32(36 + frames * 4)
    data.append("WAVE".data(using: .ascii)!)
    data.append("fmt ".data(using: .ascii)!); u32(16); u16(1); u16(2); u32(UInt32(sampleRate)); u32(UInt32(sampleRate) * 4); u16(4); u16(16)
    data.append("data".data(using: .ascii)!); u32(frames * 4)
    for i in l.indices {
        u16(UInt16(bitPattern: Int16(max(-1, min(1, l[i])) * 32_000)))
        u16(UInt16(bitPattern: Int16(max(-1, min(1, r[i])) * 32_000)))
    }
    // Write a temporary WAV, then encode it to AAC: the app ships .m4a to keep the bundle small
    let wav = FileManager.default.temporaryDirectory.appendingPathComponent("\(name).wav")
    try! data.write(to: wav)
    defer { try? FileManager.default.removeItem(at: wav) }
    let out = "Resources/Sounds/\(name).m4a"
    let encoder = Process()
    encoder.executableURL = URL(fileURLWithPath: "/usr/bin/afconvert")
    encoder.arguments = ["-f", "m4af", "-d", "aac", "-b", "160000", "-q", "127", wav.path, out]
    try! encoder.run()
    encoder.waitUntilExit()
    precondition(encoder.terminationStatus == 0, "afconvert failed for \(name)")
    print("Wrote \(out) (\(String(format: "%.1f", Double(l.count) / sampleRate)) s)")
}

try? FileManager.default.createDirectory(atPath: "Resources/Sounds", withIntermediateDirectories: true)
// The intro animation drops 3 or 4 workspaces depending on the desktop count, so the music comes in two versions too
for desks in [3, 4] {
    var (l, r) = compose(deskCount: desks)
    normalize(&l, &r, peak: 0.6)
    writeWav("intro-music-\(desks)", l, r)
}
var (el, er) = composeEnding()
normalize(&el, &er, peak: 0.45)
writeWav("intro-end", el, er)
