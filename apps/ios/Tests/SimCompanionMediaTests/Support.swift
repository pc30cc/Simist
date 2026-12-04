import Foundation
import Testing

/// Repository root derived from this file's location (apps/ios/Tests/<target>/<file>).
let mediaRepoRoot: URL = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

func loadMediaJSON(_ relative: String) throws -> [String: Any] {
    let data = try Data(contentsOf: mediaRepoRoot.appendingPathComponent(relative))
    return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
}

func hexToBytes(_ s: String) -> [UInt8] {
    var out: [UInt8] = []
    var i = s.startIndex
    while i < s.endIndex { let j = s.index(i, offsetBy: 2); out.append(UInt8(s[i..<j], radix: 16)!); i = j }
    return out
}

func bytesToHex(_ b: [UInt8]) -> String { b.map { String(format: "%02x", $0) }.joined() }

func mediaCases(_ key: String) -> [[String: Any]] {
    ((try? loadMediaJSON("packages/test-vectors/media/media-v1.json")) ?? [:])[key] as? [[String: Any]] ?? []
}

struct NamedCase: CustomTestStringConvertible, Sendable {
    let index: Int
    let id: String
    var testDescription: String { id }
}
func namedCases(_ key: String) -> [NamedCase] {
    mediaCases(key).enumerated().map { NamedCase(index: $0.offset, id: $0.element["id"] as! String) }
}
