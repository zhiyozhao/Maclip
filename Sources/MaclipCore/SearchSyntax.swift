import Foundation

/// A precomputed application identity used by search syntax.  The catalog is
/// intentionally ephemeral: the UI builds it from clipboard history and the
/// app bundle metadata, then passes a snapshot to the search engine.
package struct AppSearchEntry: Equatable, Sendable {
    package let bundleID: String
    package let currentName: String
    package let chineseName: String?
    package let englishName: String?
    package let shortName: String?
    package let bundleTail: String
    package let pinyin: String
    package let initials: String
    package let recordCount: Int
    package let lastCopied: Date

    package init(bundleID: String, currentName: String, chineseName: String? = nil,
                 englishName: String? = nil, shortName: String? = nil,
                 bundleTail: String? = nil, pinyin: String = "", initials: String = "",
                 recordCount: Int = 0, lastCopied: Date = .distantPast) {
        self.bundleID = bundleID
        self.currentName = currentName
        self.chineseName = chineseName
        self.englishName = englishName
        self.shortName = shortName
        self.bundleTail = bundleTail ?? bundleID.split(separator: ".").last.map(String.init) ?? bundleID
        self.pinyin = pinyin
        self.initials = initials
        self.recordCount = recordCount
        self.lastCopied = lastCopied
    }
}

/// Shared v5 token classification and completion rules.  SearchQuery, the
/// syntax highlighter, and completion UI all call these functions.
package enum SearchSyntax {
    package static func shouldApplyColoring(markedRange: NSRange) -> Bool {
        markedRange.location == NSNotFound || markedRange.length == 0
    }
    package enum FilterType: String, CaseIterable, Sendable {
        case text, image, file, url

        package var label: String { rawValue }
        package var chineseLabel: String {
            switch self {
            case .text: return "文本"
            case .image: return "图片"
            case .file: return "文件"
            case .url: return "链接"
            }
        }

        package var localizedLabel: String { L10n.s("search.type.\(rawValue)") }
        package var aliases: [String] {
            switch self {
            case .text: return [label, chineseLabel, "文字"]
            case .url: return [label, chineseLabel, "link", "网址"]
            default: return [label, chineseLabel]
            }
        }

        /// The same canonical type decides both result filtering and the
        /// token recognized by syntax coloring/completions.
        package func matches(_ flags: ClipboardItem.ContentFlags) -> Bool {
            switch self {
            case .text: flags.contains(.plain)
            case .image: flags.contains(.image)
            case .file: flags.contains(.file)
            case .url: flags.contains(.url)
            }
        }
    }

    package enum Classification: Equatable, Sendable {
        case type(FilterType)
        case duration(TimeInterval)
        case app([String])
        case fuzzy
    }

    package struct Candidate: Equatable, Sendable {
        package let replacement: String
        package let description: String?
        package let app: AppSearchEntry?
        package init(_ replacement: String, description: String? = nil, app: AppSearchEntry? = nil) {
            self.replacement = replacement
            self.description = description
            self.app = app
        }
    }

    package static var typeCandidates: [Candidate] {
        FilterType.allCases.map { type in
            Candidate("#\(type.rawValue)", description: type.localizedLabel)
        }
    }

    package static func compact(_ value: String) -> String {
        value.replacingOccurrences(of: " ", with: "").lowercased()
    }

    package static func compactDisplay(_ value: String) -> String {
        value.replacingOccurrences(of: " ", with: "")
    }

    package static func classify(_ token: String, apps: [AppSearchEntry] = []) -> Classification {
        guard let first = token.first else { return .fuzzy }
        let content = String(token.dropFirst())
        switch first {
        case "#":
            let needle = compact(content)
            guard !needle.isEmpty else { return .fuzzy }
            let matches = FilterType.allCases.filter {
                $0.aliases.contains { compact($0) == needle }
            }
            return matches.count == 1 ? .type(matches[0]) : .fuzzy
        case "@":
            guard let seconds = durationSeconds(content) else { return .fuzzy }
            return .duration(seconds)
        case ">":
            guard !content.isEmpty else { return .fuzzy }
            let needle = compact(content)
            guard !needle.isEmpty else { return .fuzzy }
            // Compatibility for pure-core callers that do not have the UI's
            // catalog. SearchEngine resolves this marker against bundle tails.
            if apps.isEmpty { return .app(["__maclip_query__" + needle]) }
            let matches = apps.filter { entry in
                [entry.currentName, entry.chineseName, entry.englishName, entry.shortName,
                 entry.bundleTail]
                    .compactMap { $0 }.contains { compact($0) == needle }
            }
            guard !matches.isEmpty else { return .fuzzy }
            return .app(Array(Set(matches.map(\.bundleID))).sorted())
        default:
            return .fuzzy
        }
    }

    package static func completions(for token: String, apps: [AppSearchEntry] = []) -> [Candidate] {
        guard let first = token.first else { return [] }
        switch first {
        case "#":
            let needle = compact(String(token.dropFirst()))
            let matches = typeCandidates.filter { candidate in
                guard let type = FilterType(rawValue: String(candidate.replacement.dropFirst())) else { return false }
                return needle.isEmpty || type.aliases.contains { compact($0).hasPrefix(needle) }
            }
            return matches
        case "@":
            let content = String(token.dropFirst()).lowercased()
            if content.isEmpty { return ["@10m", "@1h", "@1d", "@1w", "@30d"].map { Candidate($0, description: durationDescription($0)) } }
            if let value = Int(content), value > 0 {
                return ["@\(value)m", "@\(value)h", "@\(value)d", "@\(value)w"].map { Candidate($0, description: durationDescription($0)) }
            }
            guard let seconds = durationSeconds(content) else { return [] }
            let standard = standardDuration(seconds)
            return [Candidate(standard, description: durationDescription(standard))]
        case ">":
            let content = compact(String(token.dropFirst()))
            guard !apps.isEmpty else { return [] }
            return apps.filter { entry in
                guard !content.isEmpty else { return true }
                return [entry.currentName, entry.chineseName, entry.englishName, entry.shortName,
                        entry.bundleTail, entry.pinyin, entry.initials]
                    .compactMap { $0 }.contains { compact($0).contains(content) }
            }.sorted {
                if $0.recordCount != $1.recordCount { return $0.recordCount > $1.recordCount }
                return $0.lastCopied > $1.lastCopied
            }.map { entry in
                Candidate(">" + compactDisplay(entry.currentName), app: entry)
            }
        default:
            return []
        }
    }

    package static func durationSeconds(_ content: String) -> TimeInterval? {
        let s = content.lowercased()
        let units: [(String, TimeInterval)] = [("minutes", 60), ("minute", 60), ("mins", 60), ("min", 60),
            ("hours", 3600), ("hour", 3600), ("hrs", 3600), ("hr", 3600), ("h", 3600),
            ("days", 86400), ("day", 86400), ("d", 86400),
            ("weeks", 604800), ("week", 604800), ("w", 604800), ("m", 60)]
        for (suffix, multiplier) in units where s.hasSuffix(suffix) {
            let number = String(s.dropLast(suffix.count))
            guard !number.isEmpty, let value = Int(number), value > 0 else { return nil }
            return TimeInterval(value) * multiplier
        }
        return nil
    }

    package static func standardDuration(_ seconds: TimeInterval) -> String {
        if seconds.truncatingRemainder(dividingBy: 604800) == 0 { return "@\(Int(seconds / 604800))w" }
        if seconds.truncatingRemainder(dividingBy: 86400) == 0 { return "@\(Int(seconds / 86400))d" }
        if seconds.truncatingRemainder(dividingBy: 3600) == 0 { return "@\(Int(seconds / 3600))h" }
        return "@\(Int(seconds / 60))m"
    }

    package static func durationDescription(_ token: String) -> String? {
        guard let s = durationSeconds(String(token.dropFirst())) else { return nil }
        if s.truncatingRemainder(dividingBy: 604800) == 0 {
            let count = Int(s / 604800)
            return String(format: L10n.s(count == 1 ? "search.duration.week" : "search.duration.weeks"), count)
        }
        if s.truncatingRemainder(dividingBy: 86400) == 0 {
            let count = Int(s / 86400)
            return String(format: L10n.s(count == 1 ? "search.duration.day" : "search.duration.days"), count)
        }
        if s.truncatingRemainder(dividingBy: 3600) == 0 {
            return String(format: L10n.s("search.duration.hours"), Int(s / 3600))
        }
        return String(format: L10n.s("search.duration.minutes"), Int(s / 60))
    }
}
