import Foundation
import KWWKAI
import LurosCore
import LurosProtocol

/// One model served by an Antigravity account, parsed from Code Assist's
/// `fetchAvailableModels` response so both `AccountDesk` and chat sessions
/// use the account's live model roster (including models newer than kwwk's
/// bundled seed, and excluding tier-disabled models).
public struct AntigravityCachedModel: Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var contextWindow: Int
    public var maxTokens: Int
    public var acceptsImages: Bool
    public var reasoning: Bool
    public var efforts: [String]
    public var thinkingLevelMap: [String: String?]?

    public init(
        id: String,
        name: String,
        contextWindow: Int,
        maxTokens: Int,
        acceptsImages: Bool,
        reasoning: Bool,
        efforts: [String],
        thinkingLevelMap: [String: String?]? = nil,
    ) {
        self.id = id
        self.name = name
        self.contextWindow = contextWindow
        self.maxTokens = maxTokens
        self.acceptsImages = acceptsImages
        self.reasoning = reasoning
        self.efforts = efforts
        self.thinkingLevelMap = thinkingLevelMap
    }

    /// Applies this live entry onto `model` while keeping `model.api`,
    /// `model.provider`, `model.baseURL`, `model.headers` and `model.cost`.
    public func applying(to original: Model) -> Model {
        var model = original
        model.name = name
        if contextWindow > 0 { model.contextWindow = contextWindow }
        if maxTokens > 0 { model.maxTokens = maxTokens }
        model.input = acceptsImages ? [.text, .image] : [.text]
        model.reasoning = reasoning
        model.thinkingLevelMap = thinkingLevelMap
        return model
    }
}

/// Parses Code Assist's `fetchAvailableModels` JSON payload into runnable chat
/// models, folding per-level variants (`-low`, `-medium`, `-high`, `-xhigh`)
/// into families with `thinkingLevelMap` so each effort selects a valid server
/// model ID.
public enum AntigravityModelParser {
    private static let retiredModels: Set<String> = [
        "gemini-2.5-flash",
        "gemini-2.5-flash-lite",
        "gemini-2.5-flash-thinking",
        "gemini-2.5-pro",
        "gemini-3.5-flash-lite",
        "gemini-3.8-flash-tiered",
        "gpt-oss-120b-medium",
    ]

    private static let levelSuffixes: [(suffix: String, level: AgentReasoningEffort, titleSuffix: String)] = [
        ("-minimal", .minimal, " (Minimal)"),
        ("-xhigh", .xhigh, " (XHigh)"),
        ("-medium", .medium, " (Medium)"),
        ("-high", .high, " (High)"),
        ("-low", .low, " (Low)"),
        ("-max", .max, " (Max)"),
    ]

    public static func parse(payload: [String: Any]) -> [AntigravityCachedModel] {
        guard let rawModels = payload["models"] as? [String: Any], !rawModels.isEmpty else {
            return []
        }

        // Follow Antigravity's picker ordering (`agentModelSorts`) when present,
        // then any remaining enabled chat models in sorted ID order.
        var orderedIDs: [String] = []
        var seenOrder: Set<String> = []
        if let sorts = payload["agentModelSorts"] as? [[String: Any]] {
            for sort in sorts {
                for group in sort["groups"] as? [[String: Any]] ?? [] {
                    for id in group["modelIds"] as? [String] ?? [] where rawModels[id] != nil {
                        if seenOrder.insert(id).inserted {
                            orderedIDs.append(id)
                        }
                    }
                }
            }
        }
        for id in rawModels.keys.sorted() where seenOrder.insert(id).inserted {
            orderedIDs.append(id)
        }

        // Precompute bundled catalog family reverse map: variantID -> (family, level)
        let catalogFamilies = ModelsCatalog.models(for: AntigravityModels.provider)
        var catalogVariantOwner: [String: (family: Model, level: AgentReasoningEffort)] = [:]
        for family in catalogFamilies {
            guard let map = family.thinkingLevelMap else { continue }
            for (levelKey, variant) in map {
                guard let variant, let effort = AgentReasoningEffort(rawValue: levelKey) else { continue }
                catalogVariantOwner[variant] = (family, effort)
            }
        }

        struct RawEntry {
            let id: String
            let dict: [String: Any]
            let familyID: String
            let level: AgentReasoningEffort?
            let catalogFamily: Model?
        }

        var enabledEntries: [RawEntry] = []
        for id in orderedIDs {
            guard let dict = rawModels[id] as? [String: Any], isEnabledChatModel(id: id, dict: dict) else {
                continue
            }
            if let mapped = catalogVariantOwner[id] {
                enabledEntries.append(RawEntry(
                    id: id,
                    dict: dict,
                    familyID: mapped.family.id,
                    level: mapped.level,
                    catalogFamily: mapped.family,
                ))
                continue
            }
            if let matched = matchSuffix(id) {
                let catalog = ModelsCatalog.model(provider: AntigravityModels.provider, id: matched.familyID)
                enabledEntries.append(RawEntry(
                    id: id,
                    dict: dict,
                    familyID: matched.familyID,
                    level: matched.level,
                    catalogFamily: catalog,
                ))
                continue
            }
            let catalog = ModelsCatalog.model(provider: AntigravityModels.provider, id: id)
            enabledEntries.append(RawEntry(
                id: id,
                dict: dict,
                familyID: id,
                level: nil,
                catalogFamily: catalog,
            ))
        }

        // Group variants under their family ID while preserving order of first appearance.
        var familyOrder: [String] = []
        var grouped: [String: [RawEntry]] = [:]
        for entry in enabledEntries {
            if grouped[entry.familyID] == nil {
                familyOrder.append(entry.familyID)
            }
            grouped[entry.familyID, default: []].append(entry)
        }

        var result: [AntigravityCachedModel] = []
        for familyID in familyOrder {
            guard let variants = grouped[familyID], let primary = variants.first else { continue }
            let leveled = variants.filter { $0.level != nil }

            // If a family has explicit level variants (e.g. -low/-medium/-high),
            // expose the family with an explicit `thinkingLevelMap` containing ONLY
            // the variants this account actually serves.
            // Exception: if there is a standalone entry with the exact `familyID`
            // and no leveled variants, emit it directly without a level map.
            if !leveled.isEmpty {
                var map: [String: String?] = [
                    AgentReasoningEffort.off.rawValue: nil,
                    AgentReasoningEffort.minimal.rawValue: nil,
                    AgentReasoningEffort.low.rawValue: nil,
                    AgentReasoningEffort.medium.rawValue: nil,
                    AgentReasoningEffort.high.rawValue: nil,
                    AgentReasoningEffort.xhigh.rawValue: nil,
                    AgentReasoningEffort.max.rawValue: nil,
                ]
                var availableLevels: Set<AgentReasoningEffort> = []
                for variant in leveled {
                    guard let level = variant.level else { continue }
                    map[level.rawValue] = variant.id
                    availableLevels.insert(level)
                }
                let efforts = AgentReasoningEffort.allCases
                    .filter { availableLevels.contains($0) }
                    .map(\.rawValue)

                let catalog = primary.catalogFamily
                let displayName = catalog?.name ?? strippedDisplayName(
                    (primary.dict["displayName"] as? String) ?? familyID,
                    fallbackID: familyID,
                )
                let metadata = modelMetadata(id: familyID, dict: primary.dict, catalog: catalog, hasLevelVariants: true)
                result.append(AntigravityCachedModel(
                    id: familyID,
                    name: displayName,
                    contextWindow: metadata.contextWindow,
                    maxTokens: metadata.maxTokens,
                    acceptsImages: metadata.acceptsImages,
                    reasoning: !efforts.isEmpty || metadata.reasoning,
                    efforts: efforts,
                    thinkingLevelMap: map,
                ))
            } else {
                let catalog = primary.catalogFamily
                let displayName = catalog?.name ?? {
                    let raw = (primary.dict["displayName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    return (raw?.isEmpty == false ? raw! : primary.id)
                }()
                let metadata = modelMetadata(id: primary.id, dict: primary.dict, catalog: catalog, hasLevelVariants: false)
                let efforts: [String]
                if let catalog {
                    efforts = supportedThinkingLevels(catalog).map(\.rawValue)
                } else if metadata.reasoning, geminiGeneration(primary.id) >= 3 {
                    efforts = [
                        AgentReasoningEffort.low.rawValue,
                        AgentReasoningEffort.medium.rawValue,
                        AgentReasoningEffort.high.rawValue,
                    ]
                } else if metadata.reasoning {
                    efforts = [
                        AgentReasoningEffort.low.rawValue,
                        AgentReasoningEffort.medium.rawValue,
                        AgentReasoningEffort.high.rawValue,
                    ]
                } else {
                    efforts = []
                }
                result.append(AntigravityCachedModel(
                    id: primary.id,
                    name: displayName,
                    contextWindow: metadata.contextWindow,
                    maxTokens: metadata.maxTokens,
                    acceptsImages: metadata.acceptsImages,
                    reasoning: metadata.reasoning,
                    efforts: efforts,
                    thinkingLevelMap: nil,
                ))
            }
        }
        return result
    }

    private static func isEnabledChatModel(id: String, dict: [String: Any]) -> Bool {
        guard !id.isEmpty, id.count <= 256, AntigravityOAuth.isChatModel(id) else { return false }
        if dict["disabled"] as? Bool == true || id.hasSuffix("-disabled") { return false }
        if let tag = dict["tagTitle"] as? String, tag.caseInsensitiveCompare("Unavailable") == .orderedSame {
            return false
        }
        if id.hasSuffix("-image") || id == "gemini-3.1-flash-image" || dict["isImageOnly"] as? Bool == true {
            return false
        }
        if retiredModels.contains(id) || id.hasPrefix("gemini-2.5-") {
            return false
        }
        return true
    }

    private static func matchSuffix(_ id: String) -> (familyID: String, level: AgentReasoningEffort)? {
        let lower = id.lowercased()
        for entry in levelSuffixes where lower.hasSuffix(entry.suffix) && id.count > entry.suffix.count {
            let prefix = String(id.dropLast(entry.suffix.count))
            return (prefix, entry.level)
        }
        return nil
    }

    private static func strippedDisplayName(_ raw: String, fallbackID: String) -> String {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { return fallbackID }
        for entry in levelSuffixes {
            if name.lowercased().hasSuffix(entry.titleSuffix.lowercased()), name.count > entry.titleSuffix.count {
                name = String(name.dropLast(entry.titleSuffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                break
            }
        }
        return name.isEmpty ? fallbackID : name
    }

    private static func modelMetadata(
        id: String,
        dict: [String: Any],
        catalog: Model?,
        hasLevelVariants: Bool,
    ) -> (contextWindow: Int, maxTokens: Int, acceptsImages: Bool, reasoning: Bool) {
        let lower = id.lowercased()
        let isClaude = lower.contains("claude")
        let defaultContext = isClaude ? 250_000 : AntigravityModels.defaultContextWindow
        let defaultOutput = isClaude ? 64_000 : 65_536

        let contextWindow: Int = catalog?.contextWindow
            ?? (dict["contextWindow"] as? Int)
            ?? (dict["maxInputTokens"] as? Int)
            ?? ((dict["maxTokens"] as? Int).flatMap { $0 >= 128_000 ? $0 : nil })
            ?? defaultContext
        let maxTokens: Int = catalog?.maxTokens
            ?? (dict["maxOutputTokens"] as? Int)
            ?? defaultOutput
        let acceptsImages: Bool = catalog?.input.contains(.image)
            ?? (dict["supportsImages"] as? Bool ?? !lower.hasPrefix("gpt-oss"))
        let reasoning: Bool = catalog?.reasoning
            ?? (dict["supportsThinking"] as? Bool)
            ?? (hasLevelVariants || (!lower.hasPrefix("gpt-oss") && !(isClaude && !lower.contains("thinking"))))
        return (contextWindow, maxTokens, acceptsImages, reasoning)
    }

    private static func geminiGeneration(_ id: String) -> Int {
        let lower = id.lowercased()
        guard let range = lower.range(of: #"(?:^|/)gemini-(\d+)"#, options: .regularExpression) else { return 0 }
        let digits = lower[range].reversed().prefix { $0.isNumber }.reversed()
        return Int(String(digits)) ?? 0
    }
}

/// Per-account live Antigravity model catalog cache, persisted without
/// credentials under `LurosDataRoot` so both `credential-import` and chat
/// session workers resolve the exact live variants for each account.
public final class AntigravityModelCache: @unchecked Sendable {
    public static let shared = AntigravityModelCache()

    private struct StoredCatalog: Codable {
        var fetchedAt: Date
        var models: [AntigravityCachedModel]
    }

    private struct Key: Hashable {
        var rootPath: String
        var storeID: String
    }

    private let lock = NSLock()
    private var memory: [Key: StoredCatalog] = [:]

    public init() {}

    public func models(for storeID: String, dataRoot: LurosDataRoot? = nil) -> [AntigravityCachedModel]? {
        let root = dataRoot ?? .current
        let key = Key(rootPath: root.url.path, storeID: storeID)
        if let cached = lock.withLock({ memory[key] }) {
            return cached.models
        }
        guard let disk = readFromDisk(storeID: storeID, dataRoot: root) else { return nil }
        lock.withLock { memory[key] = disk }
        return disk.models
    }

    public func model(for storeID: String, id: String, dataRoot: LurosDataRoot? = nil) -> AntigravityCachedModel? {
        models(for: storeID, dataRoot: dataRoot)?.first { $0.id == id }
    }

    public func store(_ models: [AntigravityCachedModel], for storeID: String, dataRoot: LurosDataRoot? = nil) {
        let root = dataRoot ?? .current
        let key = Key(rootPath: root.url.path, storeID: storeID)
        let entry = StoredCatalog(fetchedAt: Date(), models: models)
        lock.withLock { memory[key] = entry }
        writeToDisk(entry, storeID: storeID, dataRoot: root)
    }

    public func remove(storeID: String, dataRoot: LurosDataRoot? = nil) {
        let root = dataRoot ?? .current
        let key = Key(rootPath: root.url.path, storeID: storeID)
        lock.withLock { memory[key] = nil }
        let url = root.antigravityModelsFile(for: storeID)
        try? FileManager.default.removeItem(at: url)
    }

    private func readFromDisk(storeID: String, dataRoot: LurosDataRoot) -> StoredCatalog? {
        let url = dataRoot.antigravityModelsFile(for: storeID)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do {
            let data = try Data(contentsOf: url)
            return try JSONCoding.decode(StoredCatalog.self, from: data)
        } catch {
            UnreadableFile.setAside(url)
            return nil
        }
    }

    private func writeToDisk(_ catalog: StoredCatalog, storeID: String, dataRoot: LurosDataRoot) {
        let url = dataRoot.antigravityModelsFile(for: storeID)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONCoding.encode(catalog)
            try data.write(to: url, options: .atomic)
        } catch {
            // Non-fatal: in-memory cache still holds the fetched roster for this process.
        }
    }
}
