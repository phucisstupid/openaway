import AppKit
import OpenAwayCore

enum BreakSoundStage: String, CaseIterable, Identifiable {
    case start, end

    var id: Self { self }
    var title: String { self == .start ? "Break start" : "Break end" }
    var enabled: WritableKeyPath<BreakSoundSettings, Bool> {
        self == .start ? \.playsStart : \.playsEnd
    }
    var customName: WritableKeyPath<BreakSoundSettings, String?> {
        self == .start ? \.customStartName : \.customEndName
    }
}

@MainActor
final class BreakSoundPlayer {
    private let directory: URL
    private var playing: NSSound?
    private var cachedCustomData: [BreakSoundStage: Data] = [:]

    init(directory: URL) {
        self.directory = directory
    }

    func play(_ stage: BreakSoundStage, settings: BreakSoundSettings) {
        guard settings.volume > 0 else { return }
        let custom = settings[keyPath: stage.customName] == nil ? nil : loadCustomSound(stage)
        let pairName = settings.pair.systemSound(for: stage)
        if let sound = custom ?? systemSound(named: pairName) { play(sound, volume: settings.volume) }
    }

    func playWellnessTone(_ tone: CustomWellnessReminder.Tone, volume: Double) {
        guard tone != .none, volume > 0, let sound = systemSound(named: tone.rawValue.capitalized) else { return }
        play(sound, volume: volume)
    }

    func stop() {
        playing?.stop()
        playing = nil
    }

    private func systemSound(named name: String) -> NSSound? {
        NSSound(contentsOfFile: "/System/Library/Sounds/\(name).aiff", byReference: true)
    }

    private func play(_ sound: NSSound, volume: Double) {
        guard volume > 0 else { return }
        stop()
        sound.volume = Float(volume)
        playing = sound
        sound.play()
    }

    func importSound(from source: URL, for stage: BreakSoundStage) throws {
        let limit = 15 * 1024 * 1024
        let accessing = source.startAccessingSecurityScopedResource()
        defer { if accessing { source.stopAccessingSecurityScopedResource() } }
        let info = try source.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard info.isRegularFile == true, let size = info.fileSize, 0 < size, size <= limit else {
            throw ImportError.invalidSize
        }
        let handle = try FileHandle(forReadingFrom: source)
        defer { try? handle.close() }
        guard let data = try handle.read(upToCount: limit + 1), !data.isEmpty, data.count <= limit else {
            throw ImportError.invalidSize
        }
        guard NSSound(data: data) != nil else { throw ImportError.invalidSound }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: path(for: stage), options: .atomic)
        cachedCustomData[stage] = data
    }

    func removeCustomSound(_ stage: BreakSoundStage) {
        cachedCustomData.removeValue(forKey: stage)
        try? FileManager.default.removeItem(at: path(for: stage))
    }

    static func smokeCheck() -> Bool {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("OpenAwaySound-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let player = Self(directory: directory)
        let source = URL(fileURLWithPath: "/System/Library/Sounds/Glass.aiff")
        let invalid = directory.appendingPathComponent("invalid.wav")
        do {
            try player.importSound(from: source, for: .start)
            try Data("invalid audio".utf8).write(to: invalid)
            do {
                try player.importSound(from: invalid, for: .start)
                return false
            } catch ImportError.invalidSound {
                guard player.loadCustomSound(.start) != nil, player.loadCustomSound(.end) == nil else {
                    return false
                }
            }
            var silent = BreakSoundSettings()
            silent.volume = 0
            player.play(.start, settings: silent)
            guard player.playing == nil else { return false }
            player.removeCustomSound(.start)
            return player.loadCustomSound(.start) == nil && player.cachedCustomData[.start] == nil
        } catch {
            return false
        }
    }

    private func loadCustomSound(_ stage: BreakSoundStage) -> NSSound? {
        if let cached = cachedCustomData[stage] {
            return NSSound(data: cached)
        }
        let url = path(for: stage)
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let limit = 15 * 1024 * 1024
        guard let contents = try? handle.read(upToCount: limit + 1), !contents.isEmpty, contents.count <= limit,
            let sound = NSSound(data: contents)
        else { return nil }
        cachedCustomData[stage] = contents
        return sound
    }

    private func path(for stage: BreakSoundStage) -> URL {
        directory.appendingPathComponent("break-sound-\(stage.rawValue)")
    }

    private enum ImportError: LocalizedError {
        case invalidSize, invalidSound

        var errorDescription: String? {
            switch self {
            case .invalidSize: "Choose an audio file smaller than 15 MB."
            case .invalidSound: "This audio format could not be opened."
            }
        }
    }
}

extension BreakSoundSettings.Pair {
    var title: String {
        switch self {
        case .glass: "Glass and Pop"
        case .light: "Tink and Ping"
        case .soft: "Purr and Hero"
        }
    }

    func systemSound(for stage: BreakSoundStage) -> String {
        switch (self, stage) {
        case (.glass, .start): "Glass"
        case (.glass, .end): "Pop"
        case (.light, .start): "Tink"
        case (.light, .end): "Ping"
        case (.soft, .start): "Purr"
        case (.soft, .end): "Hero"
        }
    }
}
