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
            if days < 7 { return date.formatted(.dateTime.weekday(.abbreviated)).capitalizedFirst }
        }
        return monthAndDay(date, now: now).capitalizedFirst
    }

    private static func monthAndDay(_ date: Date, now: Date) -> String {
        let format = Date.FormatStyle.dateTime.month(.abbreviated).day()
        return date.formatted(Calendar.current.isDate(date, equalTo: now, toGranularity: .year) ? format : format.year())
    }

    private static func isYesterday(_ date: Date, now: Date) -> Bool {
        let calendar = Calendar.current
        return calendar.date(byAdding: .day, value: -1, to: now).map { calendar.isDate(date, inSameDayAs: $0) } ?? false
    }

    static func gap(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    static func day(_ date: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) { return String(localized: "Today") }
        if isYesterday(date, now: now) { return String(localized: "Yesterday") }
        if calendar.component(.year, from: date) != calendar.component(.year, from: now) {
            return date.formatted(.dateTime.weekday(.wide).month(.wide).day().year()).capitalizedFirst
        }
        return date.formatted(.dateTime.weekday(.wide).month(.wide).day()).capitalizedFirst
    }

    static let gapAfter: TimeInterval = 15 * 60

    static func seen(_ date: Date?, now: Date = Date()) -> String {
        guard let date else { return String(localized: "Seen") }
        let calendar = Calendar.current
        if now.timeIntervalSince(date) < 60 { return String(localized: "Seen just now") }
        if calendar.isDate(date, inSameDayAs: now) { return String(localized: "Seen \(date.formatted(date: .omitted, time: .shortened))") }
        if isYesterday(date, now: now) { return String(localized: "Seen yesterday") }
        return String(localized: "Seen \(monthAndDay(date, now: now))")
    }
}
