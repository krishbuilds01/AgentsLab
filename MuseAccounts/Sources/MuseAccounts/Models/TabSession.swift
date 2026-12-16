import AppKit
import Foundation

enum CategoryColor: String, CaseIterable, Codable {
    case blue, purple, pink, orange, green, teal, indigo, red, yellow, gray

    var displayName: String {
        rawValue.capitalized
    }

    var nsColor: NSColor {
        switch self {
        case .blue: return .systemBlue
        case .purple: return .systemPurple
        case .pink: return .systemPink
        case .orange: return .systemOrange
        case .green: return .systemGreen
        case .teal: return .systemTeal
        case .indigo: return .systemIndigo
        case .red: return .systemRed
        case .yellow: return .systemYellow
        case .gray: return .systemGray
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

    var fingerprintSeed: UInt32 {
        var hash: UInt32 = 2166136261
        for byte in id.uuidString.utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 16777619
        }
        return hash == 0 ? 0x9E3779B9 : hash
    }

    var displayName: String {
        if let custom = customName?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            return custom
        }
        return pageTitle.isEmpty ? "Muse AI" : pageTitle
    }

    var accentNSColor: NSColor {
        CategoryColor.color(forIndex: colorIndex).nsColor
    }
}

struct SSHTunnelConfig: Identifiable, Codable, Equatable {
    let id: UUID
    var label: String
    var host: String
    var sshPort: UInt16
    var username: String
    var identityFilePath: String?
    var localSocksPort: UInt16

    init(
        id: UUID = UUID(),
        label: String,
        host: String,
        sshPort: UInt16 = 22,
        username: String,
        identityFilePath: String? = nil,
        localSocksPort: UInt16 = 10810
    ) {
        self.id = id
        self.label = label
        self.host = host
        self.sshPort = sshPort
        self.username = username
        self.identityFilePath = identityFilePath
        self.localSocksPort = localSocksPort
    }

    var proxyConfig: TabProxyConfig {
        TabProxyConfig(kind: .socks5, host: "127.0.0.1", port: localSocksPort)
    }
}

struct PromptSnippet: Identifiable, Codable, Equatable {
    let id: UUID
    var title: String
    var content: String
    var createdAt: Date

    init(
        id: UUID = UUID(),
        title: String,
        content: String,
        createdAt: Date = Date()
    ) {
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

enum AppTheme: String, CaseIterable, Codable {
    case pureBlack
    case obsidianIndigo
    case deepEmerald
    case royalPlum
    case warmCrimson
    case graphiteSlate

    var displayName: String {
        switch self {
        case .pureBlack: return "Pure Black"
        case .obsidianIndigo: return "Obsidian Indigo"
        case .deepEmerald: return "Deep Emerald"
        case .royalPlum: return "Royal Plum"
        case .warmCrimson: return "Warm Crimson"
        case .graphiteSlate: return "Graphite Slate"
        }
    }

    var shellBackground: NSColor {
        switch self {
        case .pureBlack: return NSColor(calibratedRed: 0.02, green: 0.02, blue: 0.025, alpha: 1.0)
        case .obsidianIndigo: return NSColor(calibratedRed: 0.055, green: 0.071, blue: 0.125, alpha: 1.0)
        case .deepEmerald: return NSColor(calibratedRed: 0.047, green: 0.102, blue: 0.086, alpha: 1.0)
        case .royalPlum: return NSColor(calibratedRed: 0.098, green: 0.063, blue: 0.133, alpha: 1.0)
        case .warmCrimson: return NSColor(calibratedRed: 0.125, green: 0.059, blue: 0.075, alpha: 1.0)
        case .graphiteSlate: return NSColor(calibratedRed: 0.095, green: 0.102, blue: 0.118, alpha: 1.0)
        }
    }

    var sidebarBackground: NSColor {
        switch self {
        case .pureBlack: return NSColor(calibratedRed: 0.045, green: 0.045, blue: 0.05, alpha: 1.0)
        case .obsidianIndigo: return NSColor(calibratedRed: 0.078, green: 0.098, blue: 0.169, alpha: 0.96)
        case .deepEmerald: return NSColor(calibratedRed: 0.067, green: 0.133, blue: 0.114, alpha: 0.96)
        case .royalPlum: return NSColor(calibratedRed: 0.129, green: 0.082, blue: 0.173, alpha: 0.96)
        case .warmCrimson: return NSColor(calibratedRed: 0.161, green: 0.078, blue: 0.098, alpha: 0.96)
        case .graphiteSlate: return NSColor(calibratedRed: 0.122, green: 0.129, blue: 0.149, alpha: 0.96)
        }
    }

    var accentColor: NSColor {
        switch self {
        case .pureBlack: return NSColor.controlAccentColor
        case .obsidianIndigo: return NSColor(calibratedRed: 0.369, green: 0.545, blue: 1.0, alpha: 1.0)
        case .deepEmerald: return NSColor(calibratedRed: 0.204, green: 0.827, blue: 0.600, alpha: 1.0)
        case .royalPlum: return NSColor(calibratedRed: 0.686, green: 0.451, blue: 1.0, alpha: 1.0)
        case .warmCrimson: return NSColor(calibratedRed: 1.0, green: 0.388, blue: 0.478, alpha: 1.0)
        case .graphiteSlate: return NSColor.controlAccentColor
        }
    }

    var cardBorderColor: NSColor {
        switch self {
        case .pureBlack: return NSColor.white.withAlphaComponent(0.10)
        default: return accentColor.withAlphaComponent(0.28)
        }
    }
}
