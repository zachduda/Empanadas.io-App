import SwiftUI
import UIKit

enum MessageTime {
    /// As the website and desktop app write it: the time today, the weekday this week, the date before (with the year when not this one).
    static func short(_ date: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        if now.timeIntervalSince(date) < 60 { return String(localized: "Now") }
        if calendar.isDate(date, inSameDayAs: now) { return date.formatted(date: .omitted, time: .shortened) }
        if let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day {
            if days == 1 { return String(localized: "Yesterday") }
            if days < 7 { return date.formatted(.dateTime.weekday(.abbreviated)) }
        }
        if calendar.component(.year, from: date) != calendar.component(.year, from: now) {
            return date.formatted(.dateTime.month(.abbreviated).day().year())
        }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }

    static func gap(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    static func day(_ date: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) { return String(localized: "Today") }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) { return String(localized: "Yesterday") }
        if calendar.component(.year, from: date) != calendar.component(.year, from: now) {
            return date.formatted(.dateTime.weekday(.wide).month(.wide).day().year())
        }
        return date.formatted(.dateTime.weekday(.wide).month(.wide).day())
    }

    static let gapAfter: TimeInterval = 15 * 60

    static func seen(_ date: Date?, now: Date = Date()) -> String {
        guard let date else { return String(localized: "Seen") }
        let calendar = Calendar.current
        if now.timeIntervalSince(date) < 60 { return String(localized: "Seen just now") }
        if calendar.isDate(date, inSameDayAs: now) { return String(localized: "Seen \(date.formatted(date: .omitted, time: .shortened))") }
        if calendar.isDateInYesterday(date) { return String(localized: "Seen yesterday") }
        return String(localized: "Seen \(date.formatted(.dateTime.month(.abbreviated).day()))")
    }
}
