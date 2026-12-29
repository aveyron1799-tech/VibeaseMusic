import Foundation

extension DrumDSP {
    static let modernTags: [[String]] = [
        ["底鼓", "低频", "基础鼓组"],
        ["军鼓", "中频", "基础鼓组"],
        ["拍手", "军鼓", "打击乐"],
        ["边击", "军鼓", "打击乐"],
        ["踩镲", "闭合", "高频"],
        ["踩镲", "开放", "高频"],
        ["沙锤", "打击乐", "高频"],
        ["铃鼓", "打击乐", "高频"],
        ["通鼓", "低频", "打击乐"],
        ["通鼓", "中频", "打击乐"],
        ["通鼓", "高频", "打击乐"],
        ["牛铃", "打击乐", "金属"],
        ["吊镲", "镲片", "高频"],
        ["节奏镲", "镲片", "高频"],
        ["康加鼓", "打击乐", "中频"],
        ["808", "低音", "低频"],
    ]

    static let dustyTags: [[String]] = [
        ["底鼓", "灰尘", "十二位"],
        ["军鼓", "灰尘", "十二位"],
        ["拍手", "军鼓", "灰尘"],
        ["边击", "军鼓", "灰尘"],
        ["踩镲", "闭合", "灰尘"],
        ["踩镲", "开放", "灰尘"],
        ["沙锤", "打击乐", "灰尘"],
        ["铃鼓", "打击乐", "灰尘"],
        ["通鼓", "低频", "灰尘"],
        ["通鼓", "中频", "灰尘"],
        ["通鼓", "高频", "灰尘"],
        ["牛铃", "打击乐", "灰尘"],
        ["吊镲", "镲片", "灰尘"],
        ["节奏镲", "镲片", "灰尘"],
        ["康加鼓", "打击乐", "灰尘"],
        ["808", "低音", "灰尘"],
    ]

    static func voiceName(pad: Int, flavor: DrumFlavor) -> String {
        let modern = ["底鼓", "军鼓", "拍手", "边击", "闭合踩镲", "开放踩镲", "沙锤", "铃鼓",
                      "低音通鼓", "中音通鼓", "高音通鼓", "牛铃", "吊镲", "节奏镲", "康加鼓", "808 低音"]
        let dusty = ["灰尘底鼓", "灰尘军鼓", "灰尘拍手", "灰尘边击", "灰尘闭合踩镲", "灰尘开放踩镲",
                     "灰尘沙锤", "灰尘铃鼓", "灰尘低音通鼓", "灰尘中音通鼓", "灰尘高音通鼓", "灰尘牛铃",
                     "灰尘吊镲", "灰尘节奏镲", "灰尘康加鼓", "灰尘 808 低音"]
        let names = flavor == .modern ? modern : dusty
        return names[min(max(pad, 0), names.count - 1)]
    }

    static func voiceTags(pad: Int, flavor: DrumFlavor) -> [String] {
        let all = flavor == .modern ? modernTags : dustyTags
        return all[min(max(pad, 0), all.count - 1)]
    }

    static func chokeGroup(pad: Int) -> Int {
        pad == 4 || pad == 5 ? 1 : 0
    }

    static func voiceSeed(pad: Int, flavor: DrumFlavor) -> UInt64 {
        let base: UInt64 = flavor == .modern ? 0x5653_3136_4D4F_4400 : 0x5653_3136_4455_5300
        return base ^ (UInt64(pad + 1) &* 0x9E37_79B9_7F4A_7C15)
    }

    static func makeVoice(pad: Int, flavor: DrumFlavor, sampleRate: Double) -> SampleBuffer {
        let seed = voiceSeed(pad: pad, flavor: flavor)
        switch pad {
        case 0: return kick(flavor: flavor, sampleRate: sampleRate, seed: seed)
        case 1: return snare(flavor: flavor, sampleRate: sampleRate, seed: seed)
        case 2: return clap(flavor: flavor, sampleRate: sampleRate, seed: seed)
        case 3: return rim(flavor: flavor, sampleRate: sampleRate, seed: seed)
        case 4: return closedHat(flavor: flavor, sampleRate: sampleRate, seed: seed)
        case 5: return openHat(flavor: flavor, sampleRate: sampleRate, seed: seed)
        case 6: return shaker(flavor: flavor, sampleRate: sampleRate, seed: seed)
        case 7: return tambourine(flavor: flavor, sampleRate: sampleRate, seed: seed)
        case 8: return tom(index: 0, flavor: flavor, sampleRate: sampleRate, seed: seed)
        case 9: return tom(index: 1, flavor: flavor, sampleRate: sampleRate, seed: seed)
        case 10: return tom(index: 2, flavor: flavor, sampleRate: sampleRate, seed: seed)
        case 11: return cowbell(flavor: flavor, sampleRate: sampleRate, seed: seed)
        case 12: return crash(flavor: flavor, sampleRate: sampleRate, seed: seed)
        case 13: return ride(flavor: flavor, sampleRate: sampleRate, seed: seed)
        case 14: return conga(flavor: flavor, sampleRate: sampleRate, seed: seed)
        default: return bass808(flavor: flavor, sampleRate: sampleRate, seed: seed)
        }
    }

    private static func kick(flavor: DrumFlavor, sampleRate: Double, seed: UInt64) -> SampleBuffer {
        let dusty = flavor == .dusty
        let count = frameCount(dusty ? 0.54 : 0.58, sampleRate)
        let startFrequency = dusty ? 188.0 : 176.0
        let endFrequency = dusty ? 43.0 : 48.0
        let sweepRate = dusty ? 31.0 : 37.0

        var body = sweepSine(count, sampleRate: sampleRate,
                             startFrequency: startFrequency, endFrequency: endFrequency,
                             sweepRate: sweepRate)
        let overtone = sweepSine(count, sampleRate: sampleRate,
                                 startFrequency: startFrequency * 2, endFrequency: endFrequency * 2,
                                 sweepRate: sweepRate * 1.1)
        addScaled(overtone, to: &body, gain: dusty ? 0.22 : 0.16)
        let bodyEnvelope = attackDecayEnvelope(count, sampleRate: sampleRate,
                                               attackSeconds: dusty ? 0.0028 : 0.0014,
                                               decayRate: dusty ? 8.6 : 9.4)
        var tone = multiply(body, bodyEnvelope)

        let clickEnvelope = burstEnvelope(count, sampleRate: sampleRate,
                                          onsets: [(0, 1, 185)], attackMs: 0.15)
        let clickNoise = bandPass(noise(count, seed: seed ^ 0x11), sampleRate: sampleRate,
                                  center: dusty ? 1_750 : 2_650, q: 0.8)
        addScaled(multiply(clickNoise, clickEnvelope), to: &tone, gain: dusty ? 0.12 : 0.28)
        let clickTone = multiply(sine(count, sampleRate: sampleRate, frequency: dusty ? 1_080 : 1_520),
                                 clickEnvelope)
        addScaled(clickTone, to: &tone, gain: dusty ? 0.08 : 0.18)

        if dusty {
            let thump = lowPass(noise(count, seed: seed ^ 0x22), sampleRate: sampleRate, cutoff: 340)
            let thumpEnvelope = attackDecayEnvelope(count, sampleRate: sampleRate,
                                                    attackSeconds: 0.003, decayRate: 34)
            addScaled(multiply(thump, thumpEnvelope), to: &tone, gain: 0.12)
        }

        let shaped = softClip(tone, drive: dusty ? 2.2 : 2.55)
        return finish([shaped], sampleRate: sampleRate, flavor: flavor,
                      fadeInMs: 0.2, fadeOutMs: 22, dustyLowPass: 2_200, dustyDrive: 1.25)
    }

    private static func snare(flavor: DrumFlavor, sampleRate: Double, seed: UInt64) -> SampleBuffer {
        let dusty = flavor == .dusty
        let count = frameCount(dusty ? 0.32 : 0.37, sampleRate)
        let low = dusty ? 166.0 : 188.0
        let high = dusty ? 289.0 : 326.0

        var body = sweepSine(count, sampleRate: sampleRate,
                             startFrequency: low * 1.16, endFrequency: low, sweepRate: 36)
        let upperMode = sweepSine(count, sampleRate: sampleRate,
                                  startFrequency: high * 1.14, endFrequency: high, sweepRate: 42)
        addScaled(upperMode, to: &body, gain: dusty ? 0.5 : 0.58)
        let bodyEnvelope = attackDecayEnvelope(count, sampleRate: sampleRate,
                                               attackSeconds: 0.0005, decayRate: dusty ? 18 : 21)
        body = softClip(multiply(body, bodyEnvelope), drive: 1.7)

        let wire = bandPass(noise(count, seed: seed ^ 0x31), sampleRate: sampleRate,
                            center: dusty ? 1_500 : 1_900, q: 0.9)
        let wireEnvelope = attackDecayEnvelope(count, sampleRate: sampleRate,
                                               attackSeconds: 0.0008, decayRate: dusty ? 13.5 : 15)
        var wires = multiply(wire, wireEnvelope)
        let snap = bandPass(noise(count, seed: seed ^ 0x32), sampleRate: sampleRate,
                            center: dusty ? 2_400 : 3_200, q: 1.1)
        let snapEnvelope = attackDecayEnvelope(count, sampleRate: sampleRate,
                                               attackSeconds: 0.0003, decayRate: dusty ? 32 : 42)
        addScaled(multiply(snap, snapEnvelope), to: &wires, gain: 0.35)
        wires = lowPass(wires, sampleRate: sampleRate, cutoff: dusty ? 5_000 : 5_500)

        var mix = zeros(count)
        addScaled(body, to: &mix, gain: dusty ? 0.32 : 0.42)
        addScaled(wires, to: &mix, gain: 1.0)
        if dusty {
            let dust = bandPass(noise(count, seed: seed ^ 0x37), sampleRate: sampleRate,
                                center: 950, q: 0.8)
            let dustEnvelope = attackDecayEnvelope(count, sampleRate: sampleRate,
                                                   attackSeconds: 0.002, decayRate: 22)
            addScaled(multiply(dust, dustEnvelope), to: &mix, gain: 0.12)
        }
        mix = softClip(mix, drive: 1.4)
        return finish([mix], sampleRate: sampleRate, flavor: flavor,
                      fadeInMs: 0.2, fadeOutMs: 18, dustyLowPass: 5_500, dustyDrive: 1.3)
    }

    private static func clap(flavor: DrumFlavor, sampleRate: Double, seed: UInt64) -> SampleBuffer {
        let dusty = flavor == .dusty
        let count = frameCount(dusty ? 0.39 : 0.44, sampleRate)
        let spacing = dusty ? 0.0125 : 0.0095
        let onsets: [(time: Double, gain: Float, decayRate: Double)] = [
            (0, 0.72, 105),
            (spacing, 0.94, 105),
            (spacing * 2, 0.78, 105),
            (spacing * 3, 0.92, dusty ? 12.2 : 13.5),
        ]
        let envelope = burstEnvelope(count, sampleRate: sampleRate, onsets: onsets, attackMs: 0.35)

        let bodyTone = bandPass(noise(count, seed: seed ^ 0x41), sampleRate: sampleRate,
                                center: dusty ? 1_100 : 1_300, q: 1.2)
        let bright = bandPass(noise(count, seed: seed ^ 0x42), sampleRate: sampleRate,
                              center: dusty ? 2_200 : 2_600, q: 1.0)
        var body = bodyTone
        addScaled(bright, to: &body, gain: 0.35)
        body = highPass(body, sampleRate: sampleRate, cutoff: 450)
        body = lowPass(body, sampleRate: sampleRate, cutoff: dusty ? 4_200 : 5_000)
        var mix = multiply(body, envelope)
        if dusty {
            let room = lowPass(noise(count, seed: seed ^ 0x43), sampleRate: sampleRate, cutoff: 900)
            addScaled(multiply(room, envelope), to: &mix, gain: 0.12)
        }
        mix = softClip(mix, drive: 1.6)
        return finish([mix], sampleRate: sampleRate, flavor: flavor,
                      fadeInMs: 0.2, fadeOutMs: 20, dustyLowPass: 4_200, dustyDrive: 1.35)
    }

    private static func rim(flavor: DrumFlavor, sampleRate: Double, seed: UInt64) -> SampleBuffer {
        let dusty = flavor == .dusty
        let count = frameCount(dusty ? 0.12 : 0.135, sampleRate)
        let frequencies = dusty ? [450.0, 1_200.0, 2_000.0] : [520.0, 1_450.0, 2_400.0]
        let gains: [Float] = [0.75, 0.75, 0.55]
        let decayRates: [Double] = dusty ? [66, 86, 104] : [58, 76, 94]

        var mix = zeros(count)
        for index in frequencies.indices {
            let tone = sweepSine(count, sampleRate: sampleRate,
                                 startFrequency: frequencies[index] * 1.03,
                                 endFrequency: frequencies[index], sweepRate: 50)
            let envelope = attackDecayEnvelope(count, sampleRate: sampleRate,
                                               attackSeconds: 0.0002, decayRate: decayRates[index])
            addScaled(multiply(tone, envelope), to: &mix, gain: gains[index])
        }
        let click = bandPass(noise(count, seed: seed ^ 0x51), sampleRate: sampleRate,
                             center: dusty ? 1_800 : 2_300, q: 1.4)
        let clickEnvelope = burstEnvelope(count, sampleRate: sampleRate,
                                          onsets: [(0, 1, 150)], attackMs: 0.15)
        addScaled(multiply(click, clickEnvelope), to: &mix, gain: dusty ? 0.28 : 0.35)
        mix = softClip(mix, drive: 1.8)
        return finish([mix], sampleRate: sampleRate, flavor: flavor,
                      fadeInMs: 0.15, fadeOutMs: 12, dustyLowPass: 4_000, dustyDrive: 1.3)
    }

    private static func closedHat(flavor: DrumFlavor, sampleRate: Double, seed: UInt64) -> SampleBuffer {
        let dusty = flavor == .dusty
        let count = frameCount(dusty ? 0.085 : 0.092, sampleRate)
        let frequencies = dusty
            ? [2_580.0, 3_040.0, 3_610.0, 4_260.0, 4_980.0, 5_800.0]
            : [2_960.0, 3_480.0, 4_120.0, 4_870.0, 5_680.0, 6_600.0]
        var bank = metalBank(count, sampleRate: sampleRate, frequencies: frequencies, seed: seed)
        bank = bandPass(bank, sampleRate: sampleRate, center: dusty ? 5_400 : 6_600, q: 0.65)
        let air = bandPass(noise(count, seed: seed ^ 0x61), sampleRate: sampleRate,
                           center: dusty ? 5_200 : 6_800, q: 0.7)
        let envelope = attackDecayEnvelope(count, sampleRate: sampleRate,
                                           attackSeconds: 0.0003, decayRate: dusty ? 74 : 80)
        var mix = zeros(count)
        addScaled(multiply(bank, envelope), to: &mix, gain: 0.76)
        addScaled(multiply(air, envelope), to: &mix, gain: 0.28)
        mix = highPass(mix, sampleRate: sampleRate, cutoff: dusty ? 3_400 : 4_500)
        mix = lowPass(mix, sampleRate: sampleRate, cutoff: dusty ? 9_500 : 11_500)
        return finish([mix], sampleRate: sampleRate, flavor: flavor,
                      fadeInMs: 0.15, fadeOutMs: 5, dustyLowPass: 9_000, dustyDrive: 1.2)
    }

    private static func openHat(flavor: DrumFlavor, sampleRate: Double, seed: UInt64) -> SampleBuffer {
        let dusty = flavor == .dusty
        let count = frameCount(dusty ? 0.48 : 0.58, sampleRate)
        let frequencies = dusty
            ? [2_480.0, 2_920.0, 3_480.0, 4_100.0, 4_830.0, 5_680.0]
            : [2_800.0, 3_300.0, 3_920.0, 4_620.0, 5_450.0, 6_400.0]
        var bank = metalBank(count, sampleRate: sampleRate, frequencies: frequencies, seed: seed)
        bank = bandPass(bank, sampleRate: sampleRate, center: dusty ? 5_300 : 6_400, q: 0.65)
        let air = bandPass(noise(count, seed: seed ^ 0x71), sampleRate: sampleRate,
                           center: dusty ? 5_200 : 6_500, q: 0.65)
        let slow = decayEnvelope(count, sampleRate: sampleRate, rate: dusty ? 7.6 : 6.9)
        let fast = decayEnvelope(count, sampleRate: sampleRate, rate: 32)
        var envelope = scaled(slow, by: 0.7)
        addScaled(fast, to: &envelope, gain: 0.5)

        var mix = zeros(count)
        addScaled(multiply(bank, envelope), to: &mix, gain: 0.78)
        addScaled(multiply(air, envelope), to: &mix, gain: 0.3)
        mix = highPass(mix, sampleRate: sampleRate, cutoff: dusty ? 3_400 : 4_300)
        mix = lowPass(mix, sampleRate: sampleRate, cutoff: dusty ? 9_500 : 11_500)
        return finish([mix], sampleRate: sampleRate, flavor: flavor,
                      fadeInMs: 0.2, fadeOutMs: 28, dustyLowPass: 9_000, dustyDrive: 1.2)
    }

    private static func shaker(flavor: DrumFlavor, sampleRate: Double, seed: UInt64) -> SampleBuffer {
        let dusty = flavor == .dusty
        let count = frameCount(dusty ? 0.155 : 0.17, sampleRate)
        var shaped = bandPass(noise(count, seed: seed ^ 0x81), sampleRate: sampleRate,
                              center: dusty ? 4_800 : 5_800, q: 1.0)
        shaped = lowPass(shaped, sampleRate: sampleRate, cutoff: dusty ? 9_000 : 11_000)
        let envelope = burstEnvelope(
            count, sampleRate: sampleRate,
            onsets: [(0, 0.6, dusty ? 23 : 21), (0.03, 0.55, dusty ? 27 : 24)],
            attackMs: dusty ? 7 : 5
        )
        let mix = multiply(shaped, envelope)
        return finish([mix], sampleRate: sampleRate, flavor: flavor,
                      fadeInMs: 0.5, fadeOutMs: 12, dustyLowPass: 8_500, dustyDrive: 1.2)
    }

    private static func tambourine(flavor: DrumFlavor, sampleRate: Double, seed: UInt64) -> SampleBuffer {
        let dusty = flavor == .dusty
        let count = frameCount(dusty ? 0.3 : 0.34, sampleRate)
        let frequencies = dusty
            ? [3_800.0, 4_350.0, 5_000.0, 5_700.0, 6_500.0, 7_300.0]
            : [4_200.0, 4_800.0, 5_500.0, 6_300.0, 7_200.0, 8_100.0]
        var bank = metalBank(count, sampleRate: sampleRate, frequencies: frequencies, seed: seed)
        bank = bandPass(bank, sampleRate: sampleRate, center: dusty ? 5_600 : 6_600, q: 0.65)
        let air = bandPass(noise(count, seed: seed ^ 0x91), sampleRate: sampleRate,
                           center: dusty ? 5_200 : 6_500, q: 0.7)
        let envelope = burstEnvelope(
            count, sampleRate: sampleRate,
            onsets: [(0, 0.85, dusty ? 12.5 : 11), (0.001, 0.5, 46)],
            attackMs: 0.2
        )
        var mix = zeros(count)
        addScaled(multiply(bank, envelope), to: &mix, gain: 0.75)
        addScaled(multiply(air, envelope), to: &mix, gain: 0.28)
        mix = highPass(mix, sampleRate: sampleRate, cutoff: dusty ? 3_800 : 4_600)
        mix = lowPass(mix, sampleRate: sampleRate, cutoff: dusty ? 9_000 : 11_500)
        return finish([mix], sampleRate: sampleRate, flavor: flavor,
                      fadeInMs: 0.2, fadeOutMs: 22, dustyLowPass: 8_800, dustyDrive: 1.2)
    }

    private static func tom(index: Int, flavor: DrumFlavor, sampleRate: Double, seed: UInt64) -> SampleBuffer {
        let dusty = flavor == .dusty
        let bases: [Double] = dusty ? [74, 110, 158] : [82, 122, 174]
        let durations: [Double] = dusty ? [0.55, 0.45, 0.36] : [0.62, 0.5, 0.4]
        let decays: [Double] = dusty ? [8.8, 11.4, 14.2] : [8.0, 10.5, 13.0]
        let fundamental = bases[index]
        let count = frameCount(durations[index], sampleRate)
        let startRatio = dusty ? 1.62 : 1.54

        var body = sweepSine(count, sampleRate: sampleRate,
                             startFrequency: fundamental * startRatio,
                             endFrequency: fundamental, sweepRate: 24 + Double(index) * 4)
        let mode2 = sweepSine(count, sampleRate: sampleRate,
                              startFrequency: fundamental * 1.59 * startRatio,
                              endFrequency: fundamental * 1.59,
                              sweepRate: 30 + Double(index) * 4)
        let mode3 = sweepSine(count, sampleRate: sampleRate,
                              startFrequency: fundamental * 2.14 * startRatio,
                              endFrequency: fundamental * 2.14,
                              sweepRate: 36 + Double(index) * 4)
        addScaled(mode2, to: &body, gain: 0.28)
        addScaled(mode3, to: &body, gain: 0.14)
        let bodyEnvelope = attackDecayEnvelope(count, sampleRate: sampleRate,
                                               attackSeconds: 0.002, decayRate: decays[index])
        var mix = multiply(body, bodyEnvelope)
        let stick = bandPass(noise(count, seed: seed ^ 0xA1), sampleRate: sampleRate,
                             center: 900, q: 1.1)
        let stickEnvelope = burstEnvelope(count, sampleRate: sampleRate,
                                          onsets: [(0, 1, 85)], attackMs: 0.3)
        addScaled(multiply(stick, stickEnvelope), to: &mix, gain: 0.22)
        mix = softClip(mix, drive: 1.4)
        mix = lowPass(mix, sampleRate: sampleRate, cutoff: dusty ? 3_000 : 4_500)
        return finish([mix], sampleRate: sampleRate, flavor: flavor,
                      fadeInMs: 0.2, fadeOutMs: 25, dustyLowPass: 3_200, dustyDrive: 1.2)
    }

    private static func cowbell(flavor: DrumFlavor, sampleRate: Double, seed: UInt64) -> SampleBuffer {
        let dusty = flavor == .dusty
        let count = frameCount(dusty ? 0.36 : 0.42, sampleRate)
        let first = dusty ? 520.0 : 578.0
        let second = dusty ? 770.0 : 845.0
        var body = square(count, sampleRate: sampleRate, frequency: first, drive: 3)
        let upper = square(count, sampleRate: sampleRate, frequency: second, drive: 3)
        addScaled(upper, to: &body, gain: 0.85)
        body = bandPass(body, sampleRate: sampleRate, center: dusty ? 800 : 900, q: 1.4)
        body = highPass(body, sampleRate: sampleRate, cutoff: 420)
        body = lowPass(body, sampleRate: sampleRate, cutoff: dusty ? 3_000 : 4_500)

        let ring = decayEnvelope(count, sampleRate: sampleRate, rate: dusty ? 12.5 : 10.5)
        let click = burstEnvelope(count, sampleRate: sampleRate,
                                  onsets: [(0, 0.35, 52)], attackMs: 0.2)
        var envelope = scaled(ring, by: 0.85)
        add(click, to: &envelope)
        var mix = multiply(body, envelope)
        mix = softClip(mix, drive: 1.3)
        return finish([mix], sampleRate: sampleRate, flavor: flavor,
                      fadeInMs: 0.2, fadeOutMs: 18, dustyLowPass: 3_000, dustyDrive: 1.2)
    }

    private static func crash(flavor: DrumFlavor, sampleRate: Double, seed: UInt64) -> SampleBuffer {
        let dusty = flavor == .dusty
        let count = frameCount(dusty ? 1.8 : 2.05, sampleRate)
        let frequencies = dusty
            ? [1_550.0, 2_010.0, 2_520.0, 3_100.0, 3_800.0, 4_620.0, 5_500.0, 6_450.0]
            : [1_800.0, 2_350.0, 2_950.0, 3_620.0, 4_450.0, 5_400.0, 6_450.0, 7_550.0]
        let slow = decayEnvelope(count, sampleRate: sampleRate, rate: dusty ? 2.7 : 2.45)
        let fast = decayEnvelope(count, sampleRate: sampleRate, rate: 14.5)
        var envelope = scaled(slow, by: 0.75)
        addScaled(fast, to: &envelope, gain: 0.55)

        var channels: [[Float]] = []
        for channel in 0..<2 {
            let channelSeed = seed ^ (0xA5A5_0000_0000_0000 &+ UInt64(channel) &* 0x9E37_79B9)
            var bank = metalBank(count, sampleRate: sampleRate, frequencies: frequencies,
                                 seed: channelSeed, fmIndex: 2.8)
            bank = bandPass(bank, sampleRate: sampleRate, center: dusty ? 4_000 : 5_000, q: 0.55)
            let air = bandPass(noise(count, seed: channelSeed ^ 0x55), sampleRate: sampleRate,
                               center: dusty ? 3_600 : 4_500, q: 0.6)
            var mix = multiply(bank, envelope)
            addScaled(multiply(air, envelope), to: &mix, gain: 0.45)
            mix = highPass(mix, sampleRate: sampleRate, cutoff: dusty ? 1_200 : 1_500)
            mix = lowPass(mix, sampleRate: sampleRate, cutoff: dusty ? 8_500 : 12_000)
            channels.append(mix)
        }
        return finish(channels, sampleRate: sampleRate, flavor: flavor,
                      fadeInMs: 0.3, fadeOutMs: 40, dustyLowPass: 8_000, dustyDrive: 1.2)
    }

    private static func ride(flavor: DrumFlavor, sampleRate: Double, seed: UInt64) -> SampleBuffer {
        let dusty = flavor == .dusty
        let count = frameCount(dusty ? 1.2 : 1.4, sampleRate)
        let pingFrequencies = dusty ? [1_480.0, 2_210.0, 2_980.0] : [1_650.0, 2_470.0, 3_290.0]
        let washFrequencies = dusty
            ? [2_050.0, 2_550.0, 3_150.0, 3_900.0, 4_700.0, 5_700.0]
            : [2_300.0, 2_850.0, 3_500.0, 4_300.0, 5_200.0, 6_300.0]
        let pingEnvelope = decayEnvelope(count, sampleRate: sampleRate, rate: dusty ? 12.5 : 11)
        let slow = decayEnvelope(count, sampleRate: sampleRate, rate: dusty ? 3.6 : 3.2)
        let fast = decayEnvelope(count, sampleRate: sampleRate, rate: 21)
        var washEnvelope = scaled(slow, by: 0.65)
        addScaled(fast, to: &washEnvelope, gain: 0.38)

        var channels: [[Float]] = []
        for channel in 0..<2 {
            let channelSeed = seed ^ (0x5A5A_0000_0000_0000 &+ UInt64(channel) &* 0x9E37_79B9)
            var mix = zeros(count)
            var ping = zeros(count)
            let pingGains: [Float] = [1, 0.6, 0.42]
            for index in pingFrequencies.indices {
                let tone = sine(count, sampleRate: sampleRate,
                                frequency: pingFrequencies[index] + Double(channel) * 3.1,
                                phaseOffset: Double(channel) * 0.7)
                addScaled(tone, to: &ping, gain: pingGains[index])
            }
            addScaled(multiply(ping, pingEnvelope), to: &mix, gain: 0.32)

            var bank = metalBank(count, sampleRate: sampleRate, frequencies: washFrequencies,
                                 seed: channelSeed, fmIndex: 2.2)
            bank = bandPass(bank, sampleRate: sampleRate, center: dusty ? 4_300 : 5_200, q: 0.65)
            let air = bandPass(noise(count, seed: channelSeed ^ 0x77), sampleRate: sampleRate,
                               center: dusty ? 4_200 : 5_200, q: 0.65)
            addScaled(multiply(bank, washEnvelope), to: &mix, gain: 0.72)
            addScaled(multiply(air, washEnvelope), to: &mix, gain: 0.28)
            mix = highPass(mix, sampleRate: sampleRate, cutoff: 1_600)
            mix = lowPass(mix, sampleRate: sampleRate, cutoff: dusty ? 8_500 : 11_000)
            channels.append(mix)
        }
        return finish(channels, sampleRate: sampleRate, flavor: flavor,
                      fadeInMs: 0.3, fadeOutMs: 30, dustyLowPass: 8_000, dustyDrive: 1.2)
    }

    private static func conga(flavor: DrumFlavor, sampleRate: Double, seed: UInt64) -> SampleBuffer {
        let dusty = flavor == .dusty
        let count = frameCount(dusty ? 0.28 : 0.32, sampleRate)
        let fundamental = dusty ? 212.0 : 235.0
        var body = sweepSine(count, sampleRate: sampleRate,
                             startFrequency: fundamental * 1.24,
                             endFrequency: fundamental, sweepRate: 40)
        let secondMode = sweepSine(count, sampleRate: sampleRate,
                                   startFrequency: fundamental * 1.51 * 1.2,
                                   endFrequency: fundamental * 1.51, sweepRate: 46)
        addScaled(secondMode, to: &body, gain: 0.24)
        let bodyEnvelope = attackDecayEnvelope(count, sampleRate: sampleRate,
                                               attackSeconds: 0.0012, decayRate: dusty ? 21 : 19)
        var mix = multiply(body, bodyEnvelope)
        let slap = bandPass(noise(count, seed: seed ^ 0xB1), sampleRate: sampleRate,
                            center: dusty ? 1_200 : 1_400, q: 1.4)
        let slapEnvelope = burstEnvelope(count, sampleRate: sampleRate,
                                         onsets: [(0, 1, 78)], attackMs: 0.2)
        addScaled(multiply(slap, slapEnvelope), to: &mix, gain: dusty ? 0.12 : 0.18)
        mix = softClip(mix, drive: 1.2)
        mix = lowPass(mix, sampleRate: sampleRate, cutoff: dusty ? 3_000 : 4_000)
        return finish([mix], sampleRate: sampleRate, flavor: flavor,
                      fadeInMs: 0.2, fadeOutMs: 20, dustyLowPass: 3_000, dustyDrive: 1.2)
    }

    private static func bass808(flavor: DrumFlavor, sampleRate: Double, seed: UInt64) -> SampleBuffer {
        let dusty = flavor == .dusty
        let count = frameCount(dusty ? 1.3 : 1.45, sampleRate)
        let startFrequency = dusty ? 82.0 : 78.0
        let endFrequency = dusty ? 41.0 : 43.0
        let sweepRate = dusty ? 24.0 : 28.0
        var body = sweepSine(count, sampleRate: sampleRate,
                             startFrequency: startFrequency, endFrequency: endFrequency,
                             sweepRate: sweepRate)
        let second = sweepSine(count, sampleRate: sampleRate,
                               startFrequency: startFrequency * 2, endFrequency: endFrequency * 2,
                               sweepRate: sweepRate * 1.05)
        addScaled(second, to: &body, gain: 0.12)
        let bodyEnvelope = attackDecayEnvelope(count, sampleRate: sampleRate,
                                               attackSeconds: 0.002, decayRate: dusty ? 2.9 : 2.6)
        var mix = multiply(body, bodyEnvelope)
        mix = softClip(mix, drive: dusty ? 1.8 : 2.4)
        let clickEnvelope = burstEnvelope(count, sampleRate: sampleRate,
                                          onsets: [(0, 1, 200)], attackMs: 0.15)
        let click = multiply(sine(count, sampleRate: sampleRate, frequency: 1_050), clickEnvelope)
        addScaled(click, to: &mix, gain: dusty ? 0.05 : 0.09)
        let hiss = multiply(highPass(noise(count, seed: seed ^ 0xC1), sampleRate: sampleRate,
                                     cutoff: 1_500), clickEnvelope)
        addScaled(hiss, to: &mix, gain: dusty ? 0.025 : 0.05)
        return finish([mix], sampleRate: sampleRate, flavor: flavor,
                      fadeInMs: 0.2, fadeOutMs: 45, dustyLowPass: 1_000, dustyDrive: 1.2)
    }
}
