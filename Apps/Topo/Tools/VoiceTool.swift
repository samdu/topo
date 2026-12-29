import Foundation
import TopoTools

/// `topo voice`: the mind's hand on how this phone hears and speaks. Eight settings, each read and
/// written in the defaults its reader reads, so the settings sheet shows a change at once:
/// Settings' Noise suppression (`NoiseSuppression`), which the microphone reads at each press,
/// Voice temperature (`VoiceTemperature`), which the voice reads as each sentence is asked for, so a change is the next reply's,
/// Voice speed (`VoiceSpeed`), which the play queue reads as it queues each frame, so a change is heard from the next frame queued,
/// While Topo works (`WorkingSounds`), which the keeper's sounds read at each sound,
/// Open mic waits (`QuietWait`), which the conversation's rule reads at each verdict,
/// Earcons (`EarconsSetting`), which each cue reads as it sounds,
/// and Vocabulary's Name match and Keep words heard clearly (`NameMatch`), which the store follows
/// in the defaults and rebuilds the ear's session over, so a change is the next press's.
struct VoiceTool: Tool {
    /// The defaults are read and written from the service's own task; `UserDefaults` is safe there.
    private let defaults: Defaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = Defaults(store: defaults)
    }

    private struct Defaults: @unchecked Sendable { let store: UserDefaults }

    let name = "voice"
    let summary = "how this phone hears the person and speaks: the microphone's noise suppression, how readily a vocabulary word replaces what was heard, the voice's temperature and speed, the sounds while Topo works, the open microphone's wait, the earcons"
    let usage = """
    topo voice noise-suppression [status]   whether the microphone is cleaned up before it is heard
    topo voice noise-suppression on         clean it up: Apple's voice processing (noise suppression, echo
                                            cancellation, gain control), for a bus, a street, a room with music
    topo voice noise-suppression off        the microphone as it comes

    On unless turned off. A change applies from the person's next press of the microphone, on this
    phone only, and they can change it back in Settings.

    topo voice name-match [status]          how alike in spelling a heard word must be to a vocabulary word to be written as it
    topo voice name-match VALUE             set it: from \(NameMatch.said(NameMatch.range.lowerBound)) to \(NameMatch.said(NameMatch.range.upperBound)); lower swaps in vocabulary words more
                                            readily, higher only for a close match

    \(NameMatch.said(NameMatch.standardSimilarity)) unless changed. On a list of 10 words or fewer, a second pass also runs that it does
    not govern. Lower it when a name on the list keeps being missed, raise it when names turn up in place
    of ordinary words.

    topo voice keep-heard [status]          whether a word heard clearly gets no boost toward a vocabulary word only somewhat like it
    topo voice keep-heard on                on: a word heard at 0.99 or better is boosted only toward one at least 0.80 like it; another must win on what was heard alone
    topo voice keep-heard off               off: every word heard is boosted toward the vocabulary alike

    On unless turned off. Both apply from the person's next press of the microphone, on this phone
    only, and they can change them back in Settings, under Vocabulary.

    topo voice temperature [status]         how much chance your voice is drawn with
    topo voice temperature VALUE            set it: a number from \(VoiceTemperature.said(VoiceTemperature.range.lowerBound)) to \(VoiceTemperature.said(VoiceTemperature.range.upperBound)); lower is steadier, higher livelier

    \(VoiceTemperature.said(VoiceTemperature.standard)) unless changed. A change applies from the next reply read aloud, on this phone only, and they
    can change it back in Settings.

    topo voice speed [status]               how fast your voice is heard
    topo voice speed VALUE                  set it: from \(VoiceSpeed.said(VoiceSpeed.range.lowerBound)) to \(VoiceSpeed.said(VoiceSpeed.range.upperBound)) times your own pace, the pitch kept

    \(VoiceSpeed.said(VoiceSpeed.standard)) unless changed. A change applies from the next words read aloud, on this phone only,
    and they can change it back in Settings.

    topo voice working [status]             what a spoken turn sounds like while you work on it
    topo voice working off                  nothing until the reply
    topo voice working receipts             a short tone as you search the web, run a command or write prose, and one when the turn fails (the earcons' own, when they are on)
    topo voice working sounds               the tones over a soft working bed whenever you are not speaking, until the reply is read

    Sounds unless changed. The sounds are the spoken turn's: nothing sounds unless one is being
    waited for aloud. A change applies from the next sound, on this phone only, and they can
    change it back in Settings. With the phone locked or Topo behind another app, a pushed-to-talk
    turn is waited for under sounds for as long as you are working on it (fifteen minutes at most),
    and under receipts or off for two minutes at most; a slower answer is read when they come back.

    topo voice wait [status]                how long a pause runs before Topo may decide you have finished
    topo voice wait VALUE                   set it: seconds from \(QuietWait.said(QuietWait.range.lowerBound)) to \(QuietWait.said(QuietWait.range.upperBound)), in an open-mic conversation

    \(QuietWait.said(QuietWait.standard)) s unless changed. A pause that sounds unfinished is still waited through, up to 4 s. A
    change applies from the judge's next verdict, on this phone only, and they can change it back in Settings.

    topo voice earcons [status]             whether the spoken exchange sounds its cues
    topo voice earcons on                   it does: a tone as the microphone opens, as the words go,
                                            as a reply read aloud ends, and when a spoken turn fails
    topo voice earcons off                  no cues

    On unless turned off. A change applies from the next cue, on this phone only, and they can
    change it back in Settings.
    """

    func run(_ arguments: [String]) async -> ToolReply {
        guard arguments.count <= 2 else { return .usage(usage + "\n") }
        switch arguments.first {
        case "noise-suppression": return noiseSuppression(arguments)
        case "name-match": return nameMatch(arguments)
        case "keep-heard": return keepHeard(arguments)
        case "temperature": return temperature(arguments)
        case "speed": return speed(arguments)
        case "working": return working(arguments)
        case "wait": return wait(arguments)
        case "earcons": return earcons(arguments)
        default: return .usage(usage + "\n")
        }
    }

    private func noiseSuppression(_ arguments: [String]) -> ToolReply {
        switch arguments.count == 2 ? arguments[1] : "status" {
        case "status":
            return .ok("noise suppression \(NoiseSuppression.enabled(defaults.store) ? "on" : "off")\n")
        case "on":
            return set(true)
        case "off":
            return set(false)
        default:
            return .usage(usage + "\n")
        }
    }

    private func set(_ on: Bool) -> ToolReply {
        defaults.store.set(on, forKey: NoiseSuppression.key)
        return .ok("noise suppression \(on ? "on" : "off"), from the next press\n")
    }

    private func nameMatch(_ arguments: [String]) -> ToolReply {
        guard arguments.count == 2, arguments[1] != "status" else {
            return .ok("name match \(NameMatch.said(NameMatch.read(defaults.store).similarity))\n")
        }
        // Judged as the store judges it, so nothing is kept that the rescorer would not take.
        guard let value = NameMatch.judged(Double(arguments[1])) else { return .usage(usage + "\n") }
        defaults.store.set(value, forKey: NameMatch.similarityKey)
        return .ok("name match \(NameMatch.said(value)), from the next press\n")
    }

    private func keepHeard(_ arguments: [String]) -> ToolReply {
        switch arguments.count == 2 ? arguments[1] : "status" {
        case "status":
            return .ok("keep heard \(NameMatch.read(defaults.store).keepsHeard ? "on" : "off")\n")
        case "on", "off":
            let on = arguments[1] == "on"
            defaults.store.set(on, forKey: NameMatch.keepsHeardKey)
            return .ok("keep heard \(on ? "on" : "off"), from the next press\n")
        default:
            return .usage(usage + "\n")
        }
    }

    private func working(_ arguments: [String]) -> ToolReply {
        guard arguments.count == 2, arguments[1] != "status" else {
            return .ok("working sounds \(WorkingSounds.mode(defaults.store).rawValue)\n")
        }
        // Judged as the sounds judge what they read, so nothing is kept that they would not play.
        guard let mode = WorkingSounds.Mode(rawValue: arguments[1]) else { return .usage(usage + "\n") }
        defaults.store.set(mode.rawValue, forKey: WorkingSounds.key)
        return .ok("working sounds \(mode.rawValue), from the next sound\n")
    }

    private func wait(_ arguments: [String]) -> ToolReply {
        guard arguments.count == 2, arguments[1] != "status" else {
            return .ok("wait \(QuietWait.said(QuietWait.value(defaults.store))) s\n")
        }
        // Judged as the rule judges what it reads, so nothing is kept that it would not wait for.
        guard let value = QuietWait.judged(Double(arguments[1])) else { return .usage(usage + "\n") }
        defaults.store.set(value, forKey: QuietWait.key)
        return .ok("wait \(QuietWait.said(value)) s, from the next verdict\n")
    }

    private func earcons(_ arguments: [String]) -> ToolReply {
        switch arguments.count == 2 ? arguments[1] : "status" {
        case "status":
            return .ok("earcons \(EarconsSetting.enabled(defaults.store) ? "on" : "off")\n")
        case "on", "off":
            let on = arguments[1] == "on"
            defaults.store.set(on, forKey: EarconsSetting.key)
            return .ok("earcons \(on ? "on" : "off"), from the next cue\n")
        default:
            return .usage(usage + "\n")
        }
    }

    private func temperature(_ arguments: [String]) -> ToolReply {
        guard arguments.count == 2, arguments[1] != "status" else {
            return .ok("temperature \(VoiceTemperature.said(Double(VoiceTemperature.value(defaults.store))))\n")
        }
        // Judged as the voice judges what it reads, so nothing is kept that it would not speak at.
        guard let value = VoiceTemperature.judged(Double(arguments[1])) else { return .usage(usage + "\n") }
        defaults.store.set(value, forKey: VoiceTemperature.key)
        return .ok("temperature \(VoiceTemperature.said(value)), from the next reply\n")
    }

    private func speed(_ arguments: [String]) -> ToolReply {
        guard arguments.count == 2, arguments[1] != "status" else {
            return .ok("speed \(VoiceSpeed.said(Double(VoiceSpeed.value(defaults.store))))\n")
        }
        // Judged as the play queue judges what it reads, so nothing is kept it would not play at.
        guard let value = VoiceSpeed.judged(Double(arguments[1])) else { return .usage(usage + "\n") }
        defaults.store.set(value, forKey: VoiceSpeed.key)
        return .ok("speed \(VoiceSpeed.said(value)), from the next words read aloud\n")
    }
}
