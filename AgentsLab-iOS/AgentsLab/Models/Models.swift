import Foundation
import SwiftUI

enum CategoryColor: String, CaseIterable, Codable {
    case blue, purple, pink, orange, green, teal, indigo, red, yellow, gray

    var displayName: String { rawValue.capitalized }

    var color: Color {
        switch self {
        case .blue: return .blue
        case .purple: return .purple
        case .pink: return .pink
        case .orange: return .orange
        case .green: return .green
        case .teal: return .teal
        case .indigo: return .indigo
        case .red: return .red
        case .yellow: return .yellow
        case .gray: return .gray
        }
    }

    static func color(forIndex index: Int) -> CategoryColor {
        let all = CategoryColor.allCases
        return all[abs(index) % all.count]
    }
}

enum LocationPreset: String, CaseIterable, Codable {
    case local
    case newYork
    case losAngeles
    case chicago
    case miami
    case austin
    case seattle

    var displayName: String {
        switch self {
        case .local: return "Your Own Location"
        case .newYork: return "US — New York"
        case .losAngeles: return "US — Los Angeles"
        case .chicago: return "US — Chicago"
        case .miami: return "US — Miami"
        case .austin: return "US — Austin"
        case .seattle: return "US — Seattle"
        }
    }

    var shortBadge: String? {
        switch self {
        case .local: return nil
        case .newYork: return "US · NYC"
        case .losAngeles: return "US · LA"
        case .chicago: return "US · CHI"
        case .miami: return "US · MIA"
        case .austin: return "US · AUS"
        case .seattle: return "US · SEA"
        }
    }

    var coordinates: (latitude: Double, longitude: Double)? {
        switch self {
        case .local: return nil
        case .newYork: return (40.7128, -74.0060)
        case .losAngeles: return (34.0522, -118.2437)
        case .chicago: return (41.8781, -87.6298)
        case .miami: return (25.7617, -80.1918)
        case .austin: return (30.2672, -97.7431)
        case .seattle: return (47.6062, -122.3321)
        }
    }

    var timeZoneID: String? {
        switch self {
        case .local: return nil
        case .newYork, .miami: return "America/New_York"
        case .chicago, .austin: return "America/Chicago"
        case .losAngeles, .seattle: return "America/Los_Angeles"
        }
    }
}

struct TabProxyConfig: Codable, Equatable {
    enum ProxyKind: String, CaseIterable, Codable {
        case http = "HTTP"
        case socks5 = "SOCKS5"
    }

    var kind: ProxyKind
    var host: String
    var port: UInt16
    var username: String?
    var password: String?

    var isValid: Bool {
        !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && port > 0
    }

    var displaySummary: String {
        "\(kind.rawValue) · \(host):\(port)"
    }
}

enum ProxyHealth: String, Codable {
    case unknown
    case working
    case failed
}

struct SavedProxy: Identifiable, Codable, Equatable {
    let id: UUID
    var label: String
    var config: TabProxyConfig
    var health: ProxyHealth
    var lastResolvedInfo: String?

    init(
        id: UUID = UUID(),
        label: String? = nil,
        config: TabProxyConfig,
        health: ProxyHealth = .unknown,
        lastResolvedInfo: String? = nil
    ) {
        self.id = id
        self.config = config
        let trimmed = label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.label = trimmed.isEmpty ? config.displaySummary : trimmed
        self.health = health
        self.lastResolvedInfo = lastResolvedInfo
    }

    enum CodingKeys: String, CodingKey {
        case id, label, config, health, lastResolvedInfo
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        label = try c.decode(String.self, forKey: .label)
        config = try c.decode(TabProxyConfig.self, forKey: .config)
        health = try c.decodeIfPresent(ProxyHealth.self, forKey: .health) ?? .unknown
        lastResolvedInfo = try c.decodeIfPresent(String.self, forKey: .lastResolvedInfo)
    }
}

struct TabCategory: Identifiable, Codable, Equatable {
    let id: UUID
    var name: String
    var color: CategoryColor
    var isCollapsed: Bool
    let createdAt: Date

    init(
        id: UUID = UUID(),
        name: String,
        color: CategoryColor = .blue,
        isCollapsed: Bool = false,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.color = color
        self.isCollapsed = isCollapsed
        self.createdAt = createdAt
    }

    enum CodingKeys: String, CodingKey {
        case id, name, color, isCollapsed, createdAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        color = try c.decodeIfPresent(CategoryColor.self, forKey: .color) ?? .blue
        isCollapsed = try c.decodeIfPresent(Bool.self, forKey: .isCollapsed) ?? false
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
    }
}

struct TabSession: Identifiable, Codable, Equatable {
    let id: UUID
    var customName: String?
    var pageTitle: String
    var homeURLString: String
    var urlString: String
    let createdAt: Date
    var colorIndex: Int
    var categoryID: UUID?
    var isPinned: Bool
    var hoverLabel: String?
    var locationPreset: LocationPreset
    var proxyConfig: TabProxyConfig?
    var isProxyEnabled: Bool
    var isFingerprintShieldEnabled: Bool
    var notes: String

    static let defaultURLString = "https://muse.ai"

    init(
        id: UUID = UUID(),
        customName: String? = nil,
        pageTitle: String = "Muse AI",
        homeURLString: String? = nil,
        urlString: String = TabSession.defaultURLString,
        createdAt: Date = Date(),
        colorIndex: Int = 0,
        categoryID: UUID? = nil,
        isPinned: Bool = false,
        hoverLabel: String? = nil,
        locationPreset: LocationPreset = .newYork,
        proxyConfig: TabProxyConfig? = nil,
        isProxyEnabled: Bool = false,
        isFingerprintShieldEnabled: Bool = true,
        notes: String = ""
    ) {
        self.id = id
        self.customName = customName
        self.pageTitle = pageTitle
        self.homeURLString = homeURLString ?? urlString
        self.urlString = urlString
        self.createdAt = createdAt
        self.colorIndex = colorIndex
        self.categoryID = categoryID
        self.isPinned = isPinned
        self.hoverLabel = hoverLabel
        self.locationPreset = locationPreset
        self.proxyConfig = proxyConfig
        self.isProxyEnabled = isProxyEnabled
        self.isFingerprintShieldEnabled = isFingerprintShieldEnabled
        self.notes = notes
    }

    enum CodingKeys: String, CodingKey {
        case id, customName, pageTitle, homeURLString, urlString, createdAt, colorIndex, categoryID, isPinned, hoverLabel, accountEmail, locationPreset, proxyConfig, isProxyEnabled, isFingerprintShieldEnabled, notes
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        customName = try c.decodeIfPresent(String.self, forKey: .customName)
        pageTitle = try c.decodeIfPresent(String.self, forKey: .pageTitle) ?? "Muse AI"
        let decodedURL = try c.decodeIfPresent(String.self, forKey: .urlString) ?? TabSession.defaultURLString
        urlString = decodedURL
        homeURLString = try c.decodeIfPresent(String.self, forKey: .homeURLString) ?? decodedURL
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        colorIndex = try c.decodeIfPresent(Int.self, forKey: .colorIndex) ?? 0
        categoryID = try c.decodeIfPresent(UUID.self, forKey: .categoryID)
        isPinned = try c.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
        let legacyEmail = try c.decodeIfPresent(String.self, forKey: .accountEmail)
        hoverLabel = try c.decodeIfPresent(String.self, forKey: .hoverLabel) ?? legacyEmail
        locationPreset = try c.decodeIfPresent(LocationPreset.self, forKey: .locationPreset) ?? .newYork
        proxyConfig = try c.decodeIfPresent(TabProxyConfig.self, forKey: .proxyConfig)
        isProxyEnabled = try c.decodeIfPresent(Bool.self, forKey: .isProxyEnabled) ?? (proxyConfig?.isValid == true)
        isFingerprintShieldEnabled = try c.decodeIfPresent(Bool.self, forKey: .isFingerprintShieldEnabled) ?? true
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encodeIfPresent(customName, forKey: .customName)
        try c.encode(pageTitle, forKey: .pageTitle)
        try c.encode(homeURLString, forKey: .homeURLString)
        try c.encode(urlString, forKey: .urlString)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(colorIndex, forKey: .colorIndex)
        try c.encodeIfPresent(categoryID, forKey: .categoryID)
        try c.encode(isPinned, forKey: .isPinned)
        try c.encodeIfPresent(hoverLabel, forKey: .hoverLabel)
        try c.encode(locationPreset, forKey: .locationPreset)
        try c.encodeIfPresent(proxyConfig, forKey: .proxyConfig)
        try c.encode(isProxyEnabled, forKey: .isProxyEnabled)
        try c.encode(isFingerprintShieldEnabled, forKey: .isFingerprintShieldEnabled)
        try c.encode(notes, forKey: .notes)
    }

    var displayName: String {
        if let custom = customName?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            return custom
        }
        return pageTitle.isEmpty ? "Muse AI" : pageTitle
    }

    var accentColor: Color {
        CategoryColor.color(forIndex: colorIndex).color
    }

    var fingerprintSeed: UInt32 {
        var hash: UInt32 = 2166136261
        for byte in id.uuidString.utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 16777619
        }
        return hash == 0 ? 0x9E3779B9 : hash
    }
}

struct PromptSnippet: Identifiable, Codable, Equatable {
    let id: UUID
    var title: String
    var content: String
    var createdAt: Date

    init(id: UUID = UUID(), title: String, content: String, createdAt: Date = Date()) {
        self.id = id
        self.title = title
        self.content = content
        self.createdAt = createdAt
    }

    static let defaults: [PromptSnippet] = [
        PromptSnippet(
            title: "Cinematic Product Shot",
            content: "Studio macro shot on brushed dark slate, soft rim lighting, shallow depth of field, 85mm f/1.4, ultra-detailed commercial photography"
        ),
        PromptSnippet(
            title: "Minimal Apple Aesthetic",
            content: "Clean minimalist composition, soft diffused daylight, frosted glass and anodized aluminum textures, subtle shadow, neutral background"
        ),
        PromptSnippet(
            title: "UGC Hook Script",
            content: "Write a 15-second conversational UGC video script with a pattern-interrupt hook in the first 2 seconds, 1 clear benefit, and a soft CTA."
        )
    ]
}

struct SSHTunnelConfig: Identifiable, Codable, Equatable {
    let id: UUID
    var label: String
    var host: String
    var sshPort: UInt16
    var username: String
    var identityFilePath: String?
    var localSocksPort: UInt16
}
