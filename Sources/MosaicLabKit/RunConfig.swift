import Foundation

/// Errors thrown while parsing a MosaicLab TOML run configuration.
public enum RunConfigError: Error, LocalizedError, Equatable {
    case invalidSyntax(line: Int, message: String)
    case invalidValue(line: Int, key: String, expected: String)
    case unknownKey(line: Int, key: String)
    case unterminatedString(line: Int)
    case unterminatedArray(line: Int)

    public var errorDescription: String? {
        switch self {
        case .invalidSyntax(let line, let message):
            return "TOML syntax error on line \(line): \(message)"
        case .invalidValue(let line, let key, let expected):
            return "Invalid value for '\(key)' on line \(line): expected \(expected)"
        case .unknownKey(let line, let key):
            return "Unknown configuration key '\(key)' on line \(line)"
        case .unterminatedString(let line):
            return "Unterminated string starting on line \(line)"
        case .unterminatedArray(let line):
            return "Unterminated array starting on line \(line)"
        }
    }
}

/// Complete, portable description of a `mosaiclab-cli` run, serializable to/from TOML
/// and convertible to an equivalent shell command.
public struct MosaicRunConfig: Equatable, Sendable {
    public var target: String
    public var sources: [String]
    public var output: String

    public var shape: String
    public var across: Int
    public var down: Int

    public var quadtreeDepth: Int
    public var quadtreeThreshold: Double
    public var quadtreeBalance: Bool
    public var quadtreeAlgorithm: String
    public var quadtreeMinTile: Int
    public var quadtreeMode: String

    public var maxReuse: Int
    public var minDistance: Int
    public var metric: String
    public var edgeWeight: Double
    public var colorTransfer: Double

    public var width: Int
    public var stroke: Double
    public var strokeColor: String

    public init(
        target: String = "",
        sources: [String] = [],
        output: String = "mosaic.png",
        shape: String = "rect",
        across: Int = 30,
        down: Int = 20,
        quadtreeDepth: Int = 3,
        quadtreeThreshold: Double = 0.15,
        quadtreeBalance: Bool = true,
        quadtreeAlgorithm: String = "adaptive",
        quadtreeMinTile: Int = 16,
        quadtreeMode: String = "balanced",
        maxReuse: Int = 0,
        minDistance: Int = 2,
        metric: String = "riemersma",
        edgeWeight: Double = 0.0,
        colorTransfer: Double = 0.0,
        width: Int = 2400,
        stroke: Double = 0.0,
        strokeColor: String = "black"
    ) {
        self.target = target
        self.sources = sources
        self.output = output
        self.shape = shape
        self.across = across
        self.down = down
        self.quadtreeDepth = quadtreeDepth
        self.quadtreeThreshold = quadtreeThreshold
        self.quadtreeBalance = quadtreeBalance
        self.quadtreeAlgorithm = quadtreeAlgorithm
        self.quadtreeMinTile = quadtreeMinTile
        self.quadtreeMode = quadtreeMode
        self.maxReuse = maxReuse
        self.minDistance = minDistance
        self.metric = metric
        self.edgeWeight = edgeWeight
        self.colorTransfer = colorTransfer
        self.width = width
        self.stroke = stroke
        self.strokeColor = strokeColor
    }

    // MARK: - TOML Serialization

    /// Serializes this configuration to a clean, commented TOML document.
    public func toTOML() -> String {
        var lines: [String] = [
            "# MosaicLab CLI Run Configuration",
            "# Run with: mosaiclab-cli --config <this-file.toml>",
            "",
            "target = \"\(Self.escapeTOMLString(target))\"",
            "output = \"\(Self.escapeTOMLString(output))\""
        ]

        if sources.isEmpty {
            lines.append("sources = []")
        } else {
            lines.append("sources = [")
            for src in sources {
                lines.append("  \"\(Self.escapeTOMLString(src))\",")
            }
            lines.append("]")
        }

        lines.append(contentsOf: [
            "",
            "[grid]",
            "shape = \"\(Self.escapeTOMLString(shape))\"",
            "across = \(across)",
            "down = \(down)",
            "",
            "[quadtree]",
            "algorithm = \"\(Self.escapeTOMLString(quadtreeAlgorithm))\"",
            "depth = \(quadtreeDepth)",
            "threshold = \(Self.formatDouble(quadtreeThreshold))",
            "balance = \(quadtreeBalance ? "true" : "false")",
            "min_tile = \(quadtreeMinTile)",
            "mode = \"\(Self.escapeTOMLString(quadtreeMode))\"",
            "",
            "[matching]",
            "metric = \"\(Self.escapeTOMLString(metric))\"",
            "max_reuse = \(maxReuse)",
            "min_distance = \(minDistance)",
            "edge_weight = \(Self.formatDouble(edgeWeight))",
            "color_transfer = \(Self.formatDouble(colorTransfer))",
            "",
            "[export]",
            "width = \(width)",
            "stroke = \(Self.formatDouble(stroke))",
            "stroke_color = \"\(Self.escapeTOMLString(strokeColor))\"",
            ""
        ])

        return lines.joined(separator: "\n")
    }

    // MARK: - CLI Command Formatting

    /// Formats an equivalent shell-escaped `mosaiclab-cli` command line.
    public func toCLICommand(binary: String = "mosaiclab-cli") -> String {
        var parts: [String] = [Self.shellEscape(binary)]

        if !target.isEmpty {
            parts.append("--target \(Self.shellEscape(target))")
        }
        for src in sources {
            parts.append("--sources \(Self.shellEscape(src))")
        }
        if !output.isEmpty {
            parts.append("--output \(Self.shellEscape(output))")
        }

        parts.append("--shape \(Self.shellEscape(shape))")
        parts.append("--across \(across)")
        parts.append("--down \(down)")

        if shape.lowercased() == "quadtree" || shape.lowercased() == "adaptive" {
            parts.append("--quadtree-algo \(Self.shellEscape(quadtreeAlgorithm))")
            parts.append("--quadtree-depth \(quadtreeDepth)")
            parts.append("--quadtree-thresh \(Self.formatDouble(quadtreeThreshold))")
            parts.append("--quadtree-balance \(quadtreeBalance ? "true" : "false")")
            parts.append("--quadtree-min-tile \(quadtreeMinTile)")
            if quadtreeAlgorithm.lowercased() == "variance" {
                parts.append("--quadtree-mode \(Self.shellEscape(quadtreeMode))")
            }
        }

        parts.append("--metric \(Self.shellEscape(metric))")
        parts.append("--max-reuse \(maxReuse)")
        parts.append("--min-distance \(minDistance)")

        if edgeWeight > 0.0001 {
            parts.append("--edge-weight \(Self.formatDouble(edgeWeight))")
        }
        if colorTransfer > 0.0001 {
            parts.append("--color-transfer \(Self.formatDouble(colorTransfer))")
        }

        parts.append("--width \(width)")
        if stroke > 0.0001 {
            parts.append("--stroke \(Self.formatDouble(stroke))")
            parts.append("--stroke-color \(Self.shellEscape(strokeColor))")
        }

        return parts.joined(separator: " ")
    }

    // MARK: - TOML Parsing

    /// Parses a TOML configuration document into a `MosaicRunConfig`.
    public static func parseTOML(_ text: String) throws -> MosaicRunConfig {
        var config = MosaicRunConfig()
        let rawLines = text.components(separatedBy: .newlines)
        var currentSection = ""
        var i = 0

        while i < rawLines.count {
            let lineNum = i + 1
            let cleaned = try stripComment(rawLines[i], line: lineNum)
                .trimmingCharacters(in: .whitespacesAndNewlines)

            if cleaned.isEmpty {
                i += 1
                continue
            }

            if cleaned.hasPrefix("[") {
                guard cleaned.hasSuffix("]") else {
                    throw RunConfigError.invalidSyntax(line: lineNum, message: "Expected closing ']' for section header")
                }
                let inner = String(cleaned.dropFirst().dropLast())
                    .trimmingCharacters(in: .whitespaces)
                guard !inner.isEmpty else {
                    throw RunConfigError.invalidSyntax(line: lineNum, message: "Empty section header")
                }
                currentSection = inner.lowercased()
                i += 1
                continue
            }

            guard let eqIdx = cleaned.firstIndex(of: "=") else {
                throw RunConfigError.invalidSyntax(line: lineNum, message: "Expected 'key = value'")
            }

            let rawKey = String(cleaned[..<eqIdx]).trimmingCharacters(in: .whitespaces).lowercased()
            guard !rawKey.isEmpty else {
                throw RunConfigError.invalidSyntax(line: lineNum, message: "Empty key before '='")
            }

            var valuePart = String(cleaned[cleaned.index(after: eqIdx)...])
                .trimmingCharacters(in: .whitespaces)

            // Support multi-line arrays (e.g. `sources = [\n  "...",\n]`)
            if valuePart.hasPrefix("[") && !hasClosingBracketOutsideQuotes(valuePart) {
                var accumulated = valuePart
                let startLine = lineNum
                var closed = false
                i += 1
                while i < rawLines.count {
                    let nextLineNum = i + 1
                    let nextCleaned = try stripComment(rawLines[i], line: nextLineNum)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !nextCleaned.isEmpty {
                        accumulated += " " + nextCleaned
                        if hasClosingBracketOutsideQuotes(accumulated) {
                            closed = true
                            break
                        }
                    }
                    i += 1
                }
                guard closed else {
                    throw RunConfigError.unterminatedArray(line: startLine)
                }
                valuePart = accumulated
            }

            let qualifiedKey = currentSection.isEmpty ? rawKey : "\(currentSection).\(rawKey)"
            try applyKeyValue(qualifiedKey, rawKey: rawKey, valueString: valuePart, line: lineNum, to: &config)
            i += 1
        }

        return config
    }

    private static func applyKeyValue(
        _ qualifiedKey: String,
        rawKey: String,
        valueString: String,
        line: Int,
        to config: inout MosaicRunConfig
    ) throws {
        switch qualifiedKey {
        case "target":
            config.target = try parseString(valueString, key: rawKey, line: line)
        case "output":
            config.output = try parseString(valueString, key: rawKey, line: line)
        case "sources":
            config.sources = try parseStringArray(valueString, key: rawKey, line: line)

        case "grid.shape", "shape":
            config.shape = try parseString(valueString, key: rawKey, line: line)
        case "grid.across", "across":
            config.across = try parseInt(valueString, key: rawKey, line: line)
        case "grid.down", "down":
            config.down = try parseInt(valueString, key: rawKey, line: line)

        case "quadtree.depth", "quadtree_depth", "quadtree-depth":
            config.quadtreeDepth = try parseInt(valueString, key: rawKey, line: line)
        case "quadtree.threshold", "quadtree.thresh", "quadtree_threshold", "quadtree_thresh":
            config.quadtreeThreshold = try parseDouble(valueString, key: rawKey, line: line)
        case "quadtree.balance", "quadtree.balanced", "quadtree_balance", "quadtree_balanced":
            config.quadtreeBalance = try parseBool(valueString, key: rawKey, line: line)
        case "quadtree.algorithm", "quadtree.algo", "quadtree_algorithm", "quadtree_algo":
            config.quadtreeAlgorithm = try parseString(valueString, key: rawKey, line: line)
        case "quadtree.min_tile", "quadtree.min-tile", "quadtree_min_tile":
            config.quadtreeMinTile = try parseInt(valueString, key: rawKey, line: line)
        case "quadtree.mode", "quadtree_mode":
            config.quadtreeMode = try parseString(valueString, key: rawKey, line: line)

        case "matching.metric", "metric":
            config.metric = try parseString(valueString, key: rawKey, line: line)
        case "matching.max_reuse", "matching.max-reuse", "max_reuse":
            config.maxReuse = try parseInt(valueString, key: rawKey, line: line)
        case "matching.min_distance", "matching.min-distance", "min_distance":
            config.minDistance = try parseInt(valueString, key: rawKey, line: line)
        case "matching.edge_weight", "matching.edge-weight", "edge_weight":
            config.edgeWeight = try parseDouble(valueString, key: rawKey, line: line)
        case "matching.color_transfer", "matching.color-transfer", "color_transfer":
            config.colorTransfer = try parseDouble(valueString, key: rawKey, line: line)

        case "export.width", "width":
            config.width = try parseInt(valueString, key: rawKey, line: line)
        case "export.stroke", "stroke":
            config.stroke = try parseDouble(valueString, key: rawKey, line: line)
        case "export.stroke_color", "export.stroke-color", "stroke_color":
            config.strokeColor = try parseString(valueString, key: rawKey, line: line)

        default:
            throw RunConfigError.unknownKey(line: line, key: qualifiedKey)
        }
    }

    // MARK: - TOML Primitives

    private static func stripComment(_ lineText: String, line: Int) throws -> String {
        var result = ""
        var inDouble = false
        var inSingle = false
        var escaped = false

        for ch in lineText {
            if inDouble {
                result.append(ch)
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inDouble = false
                }
            } else if inSingle {
                result.append(ch)
                if ch == "'" {
                    inSingle = false
                }
            } else {
                if ch == "#" {
                    break
                } else if ch == "\"" {
                    inDouble = true
                    result.append(ch)
                } else if ch == "'" {
                    inSingle = true
                    result.append(ch)
                } else {
                    result.append(ch)
                }
            }
        }

        if inDouble || inSingle {
            throw RunConfigError.unterminatedString(line: line)
        }
        return result
    }

    private static func hasClosingBracketOutsideQuotes(_ text: String) -> Bool {
        var inDouble = false
        var inSingle = false
        var escaped = false
        var depth = 0

        for ch in text {
            if inDouble {
                if escaped { escaped = false }
                else if ch == "\\" { escaped = true }
                else if ch == "\"" { inDouble = false }
            } else if inSingle {
                if ch == "'" { inSingle = false }
            } else {
                if ch == "\"" { inDouble = true }
                else if ch == "'" { inSingle = true }
                else if ch == "[" { depth += 1 }
                else if ch == "]" {
                    depth -= 1
                    if depth == 0 { return true }
                }
            }
        }
        return false
    }

    private static func parseString(_ raw: String, key: String, line: Int) throws -> String {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("\"") && s.hasSuffix("\"") && s.count >= 2 {
            let inner = s.dropFirst().dropLast()
            var out = ""
            var escaped = false
            for ch in inner {
                if escaped {
                    switch ch {
                    case "\\": out.append("\\")
                    case "\"": out.append("\"")
                    case "n": out.append("\n")
                    case "r": out.append("\r")
                    case "t": out.append("\t")
                    default:
                        throw RunConfigError.invalidValue(line: line, key: key, expected: "valid escape sequence")
                    }
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else {
                    out.append(ch)
                }
            }
            if escaped {
                throw RunConfigError.unterminatedString(line: line)
            }
            return out
        } else if s.hasPrefix("'") && s.hasSuffix("'") && s.count >= 2 {
            return String(s.dropFirst().dropLast())
        }
        throw RunConfigError.invalidValue(line: line, key: key, expected: "quoted string")
    }

    private static func parseStringArray(_ raw: String, key: String, line: Int) throws -> [String] {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.hasPrefix("[") && s.hasSuffix("]") else {
            throw RunConfigError.invalidValue(line: line, key: key, expected: "array of strings")
        }
        let inner = String(s.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        if inner.isEmpty { return [] }

        var items: [String] = []
        var idx = inner.startIndex
        while idx < inner.endIndex {
            while idx < inner.endIndex && (inner[idx].isWhitespace || inner[idx] == ",") {
                idx = inner.index(after: idx)
            }
            if idx >= inner.endIndex { break }

            let quote = inner[idx]
            guard quote == "\"" || quote == "'" else {
                throw RunConfigError.invalidValue(line: line, key: key, expected: "quoted string element in array")
            }

            let start = idx
            idx = inner.index(after: idx)
            var escaped = false
            var foundEnd = false
            while idx < inner.endIndex {
                let ch = inner[idx]
                if quote == "\"" {
                    if escaped {
                        escaped = false
                    } else if ch == "\\" {
                        escaped = true
                    } else if ch == "\"" {
                        idx = inner.index(after: idx)
                        foundEnd = true
                        break
                    }
                } else {
                    if ch == "'" {
                        idx = inner.index(after: idx)
                        foundEnd = true
                        break
                    }
                }
                idx = inner.index(after: idx)
            }
            guard foundEnd else {
                throw RunConfigError.unterminatedString(line: line)
            }
            let token = String(inner[start..<idx])
            items.append(try parseString(token, key: key, line: line))
        }
        return items
    }

    private static func parseInt(_ raw: String, key: String, line: Int) throws -> Int {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "_", with: "")
        guard let v = Int(s) else {
            throw RunConfigError.invalidValue(line: line, key: key, expected: "integer")
        }
        return v
    }

    private static func parseDouble(_ raw: String, key: String, line: Int) throws -> Double {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "_", with: "")
        guard let v = Double(s) else {
            throw RunConfigError.invalidValue(line: line, key: key, expected: "number")
        }
        return v
    }

    private static func parseBool(_ raw: String, key: String, line: Int) throws -> Bool {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "true": return true
        case "false": return false
        default:
            throw RunConfigError.invalidValue(line: line, key: key, expected: "true or false")
        }
    }

    private static func escapeTOMLString(_ s: String) -> String {
        var out = ""
        for ch in s {
            switch ch {
            case "\\": out.append("\\\\")
            case "\"": out.append("\\\"")
            case "\n": out.append("\\n")
            case "\r": out.append("\\r")
            case "\t": out.append("\\t")
            default: out.append(ch)
            }
        }
        return out
    }

    private static func formatDouble(_ value: Double) -> String {
        if value.rounded() == value {
            return String(format: "%.1f", value)
        }
        let s = String(format: "%.4f", value)
        var trimmed = s
        while trimmed.hasSuffix("0") && !trimmed.hasSuffix(".0") {
            trimmed.removeLast()
        }
        return trimmed
    }

    private static func shellEscape(_ arg: String) -> String {
        if arg.isEmpty { return "''" }
        let safeSet = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_./:=@+"))
        if arg.unicodeScalars.allSatisfy({ safeSet.contains($0) }) {
            return arg
        }
        return "'" + arg.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
