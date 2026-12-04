import Foundation
import RunoDomain

func runoISO8601String(from date: Date) -> String {
    makePreciseRunoISO8601Formatter().string(from: date)
}

func parseRunoISO8601Date(_ value: String) throws -> Date {
    let precise = makePreciseRunoISO8601Formatter()
    let fallback = ISO8601DateFormatter()

    if let date = precise.date(from: value) ?? fallback.date(from: value) {
        return date
    }
    throw AgentError.invalidToolCall("Invalid ISO-8601 date-time: \(value)")
}

private func makePreciseRunoISO8601Formatter() -> ISO8601DateFormatter {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter
}
