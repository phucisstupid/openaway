import Foundation

public struct BrowserPreferences: Codable, Equatable, Sendable {
    public var tracksDomains = false
    public var blocksDomains = false
    public var blockedDomains: [String] = []

    public init() {}

    mutating func normalize() {
        blockedDomains = BrowserDomain.list(blockedDomains)
    }

    private enum CodingKeys: String, CodingKey {
        case tracksDomains, blocksDomains, blockedDomains
    }

    public init(from decoder: Decoder) throws {
        self.init()
        let values = try decoder.container(keyedBy: CodingKeys.self)
        tracksDomains = (try? values.decodeIfPresent(Bool.self, forKey: .tracksDomains)) ?? false
        blocksDomains = (try? values.decodeIfPresent(Bool.self, forKey: .blocksDomains)) ?? false
        blockedDomains =
            (try? values.decodeIfPresent(LossyArray<String>.self, forKey: .blockedDomains))?.elements ?? []
        normalize()
    }
}

public enum BrowserDomain {
    public static func normalize(_ value: String) -> String? {
        guard value.utf8.count <= 254, value.utf8.allSatisfy({ $0 < 128 }) else { return nil }
        let lowercased = value.lowercased()
        let name = lowercased.hasSuffix(".") ? String(lowercased.dropLast()) : lowercased
        guard name.utf8.count <= 253 else { return nil }
        let labels = name.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2,
            labels.allSatisfy({ label in
                !label.isEmpty && label.utf8.count <= 63 && label.first != "-" && label.last != "-"
                    && label.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
            })
        else { return nil }
        return name
    }

    public static func list(_ values: [String]) -> [String] {
        var seen = Set<String>()
        var domains: [String] = []
        for value in values {
            if let name = normalize(value.trimmingCharacters(in: .whitespacesAndNewlines)), seen.insert(name).inserted {
                domains.append(name)
                if domains.count == 250 { break }
            }
        }
        return domains
    }
}
