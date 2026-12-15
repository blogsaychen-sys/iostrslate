import Foundation

struct TranscriptItem: Identifiable, Codable, Equatable {
    let id: UUID
    let timestampMs: Int64
    let timeLabel: String
    let speakerLabel: String
    let originalText: String
    let translatedText: String
    let targetLangCode: String
    let latencyMs: Int64
    let isPartnerTurn: Bool

    init(
        id: UUID = UUID(),
        timestampMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        timeLabel: String = TranscriptItem.nowTimeString(),
        speakerLabel: String,
        originalText: String,
        translatedText: String,
        targetLangCode: String,
        latencyMs: Int64,
        isPartnerTurn: Bool = false
    ) {
        self.id = id
        self.timestampMs = timestampMs
        self.timeLabel = timeLabel
        self.speakerLabel = speakerLabel
        self.originalText = originalText
        self.translatedText = translatedText
        self.targetLangCode = targetLangCode
        self.latencyMs = latencyMs
        self.isPartnerTurn = isPartnerTurn
    }

    static func nowTimeString() -> String {
        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm:ss"
        return fmt.string(from: Date())
    }
}
