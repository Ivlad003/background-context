import Foundation

enum ProcessingMode: String, Codable, CaseIterable, Sendable { case online, local }
enum AccessMode: String, Codable, CaseIterable, Sendable { case assistant, executor }
enum AnswerLanguage: String, Codable, CaseIterable, Sendable { case ukrainian, english }
enum LiveSource: String, Codable, Sendable { case transcript, window }
enum ImportedSource: String, Codable, Sendable { case figma = "Figma", plaud = "PLAUD" }
struct SourceHit: Identifiable, Codable, Hashable, Sendable {
    var id: String { location + "#" + title }
    var title: String
    var detail: String
    var location: String // absolute file path or https URL, no line suffix
    var score: Double // 0...1
    var line: Int? = nil
    var contextID: UUID? = nil
    var privateSnapshot: Bool? = nil
    var live: LiveSource? = nil
    var imported: ImportedSource? = nil
    var workTab: UUID? = nil
    var revision:String? = nil
    var memoryID: UUID? = nil
    var isTask: Bool? = nil
    var displayOnly: Bool { privateSnapshot == true }
}
