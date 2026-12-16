import AppKit
import WinkCore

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
final class BreakSoundPlayer: NSObject, NSSoundDelegate {
    private static let maximumFileSize = 15 * 1024 * 1024

    private let directory: URL
    private var currentSound: NSSound?

    init(directory: URL) {
        self.directory = directory
        super.init()
    }

    func play(_ stage: BreakSoundStage, settings: BreakSoundSettings) {
        guard settings.volume > 0 else { return }
        let custom = settings[keyPath: stage.customName] == nil ? nil : loadCustomSound(stage)
        let pairName = settings.pair.systemSound(for: stage)
        if let sound = custom ?? systemSound(named: pairName) {
            play(sound, volume: settings.volume)
        }
    }

    func playWellnessTone(_ tone: CustomWellnessReminder.Tone, volume: Double) {
        guard tone != .none, volume > 0, let sound = systemSound(named: tone.rawValue.capitalized) else { return }
        play(sound, volume: volume)
    }

    func stop() {
        currentSound?.delegate = nil
        currentSound?.stop()
        currentSound = nil
    }

    nonisolated func sound(_ sound: NSSound, didFinishPlaying flag: Bool) {
        let finishedID = ObjectIdentifier(sound)
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                clearFinishedSound(id: finishedID)
            }
        } else {
            Task { @MainActor [weak self] in
                self?.clearFinishedSound(id: finishedID)
            }
        }
    }

    private func clearFinishedSound(id: ObjectIdentifier) {
        if let current = currentSound, ObjectIdentifier(current) == id {
            current.delegate = nil
            currentSound = nil
        }
    }

    private func systemSound(named name: String) -> NSSound? {
        NSSound(contentsOfFile: "/System/Library/Sounds/\(name).aiff", byReference: true)
    }

    private func play(_ sound: NSSound, volume: Double) {
        guard volume > 0 else { return }
        stop()
        sound.volume = Float(volume)
        sound.delegate = self
        currentSound = sound
        if !sound.play() {
            sound.delegate = nil
            currentSound = nil
        }
    }

    func importSound(from source: URL, for stage: BreakSoundStage) throws {
        let accessing = source.startAccessingSecurityScopedResource()
        defer { if accessing { source.stopAccessingSecurityScopedResource() } }
        let info = try source.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard info.isRegularFile == true, let size = info.fileSize, 0 < size, size <= Self.maximumFileSize else {
            throw ImportError.invalidSize
        }
        let handle = try FileHandle(forReadingFrom: source)
        defer { try? handle.close() }
        guard let data = try handle.read(upToCount: Self.maximumFileSize + 1),
            !data.isEmpty, data.count <= Self.maximumFileSize
        else {
            throw ImportError.invalidSize
        }
        guard NSSound(data: data) != nil else { throw ImportError.invalidSound }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: path(for: stage), options: .atomic)
    }

    func removeCustomSound(_ stage: BreakSoundStage) {
        try? FileManager.default.removeItem(at: path(for: stage))
    }

    static func smokeCheck() -> Bool {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("WinkSound-\(UUID())")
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
                guard let loaded = player.loadCustomSound(.start), player.loadCustomSound(.end) == nil else {
                    return false
                }
                player.currentSound = loaded
                player.sound(loaded, didFinishPlaying: true)
                guard player.currentSound == nil else { return false }
            }
            var silent = BreakSoundSettings()
            silent.volume = 0
            player.play(.start, settings: silent)
            guard player.currentSound == nil else { return false }
            player.removeCustomSound(.start)
            guard player.loadCustomSound(.start) == nil else { return false }
            let symlinkSound = player.path(for: .end)
            try FileManager.default.createSymbolicLink(at: symlinkSound, withDestinationURL: source)
            let rejectsSymlink = player.loadCustomSound(.end) == nil
            player.removeCustomSound(.end)
            return rejectsSymlink
        } catch {
            return false
        }
    }

    private func loadCustomSound(_ stage: BreakSoundStage) -> NSSound? {
        let url = path(for: stage)
        guard let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
            info.isRegularFile == true, info.isSymbolicLink != true, let size = info.fileSize,
            0 < size, size <= Self.maximumFileSize
        else { return nil }
        if let referenced = NSSound(contentsOf: url, byReference: true) {
            return referenced
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let contents = try? handle.read(upToCount: Self.maximumFileSize + 1),
            !contents.isEmpty, contents.count <= Self.maximumFileSize
        else { return nil }
        return NSSound(data: contents)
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
