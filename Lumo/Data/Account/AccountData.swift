import Foundation

/// Profile's data helpers: Delete my data, and the status lines of recent creations.
@MainActor
enum AccountData {
    /// Delete my data: every creation (records, files, results stored online), favourites and the settings kept on
    /// this phone. The plan and purchased credits stay (they belong to the Apple ID); so does the onboarding flag.
    /// Edit memory (per-filter intensities) lives only in the open editor session and goes with it.
    static func deleteMyData(jobs: JobStore, favourites: FavouriteFilters = .shared, defaults: UserDefaults = .standard) {
        jobs.removeEverything()
        favourites.replace(with: [], catalog: nil)
        for key in settingsKeys { defaults.removeObject(forKey: key) }
    }

    /// App settings removed by Delete my data (not credits, purchases or the onboarding flag).
    static let settingsKeys = [FavouriteFilters.defaultsKey, PurchaseStore.starterOfferKey]
}

/// "Today · Saved to Photos", "Yesterday · Kept online 1 more day", "Dec 10 · Failed, credit refunded".
enum CreationStatusLine {
    static func text(for creation: Creation, now: Date = Date(), calendar: Calendar = .current) -> String {
        "\(day(creation.createdAt, now: now, calendar: calendar)) · \(status(creation, now: now, calendar: calendar))"
    }

    static func day(_ date: Date, now: Date, calendar: Calendar) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday"
        }
        return date.formatted(Date.FormatStyle(calendar: calendar).month(.abbreviated).day())
    }

    static func status(_ creation: Creation, now: Date, calendar: Calendar) -> String {
        switch creation.status {
        case .queued, .processing: return "In progress"
        case .failed: return "Failed, credit refunded"
        case .ready:
            if creation.savedToPhotos { return "Saved to Photos" }
            let completed = creation.completedAt ?? creation.createdAt
            let left = AppConfig.resultRetentionDays * 86_400 - Int(now.timeIntervalSince(completed))
            guard left > 0 else { return "On this phone" }
            return "Kept online \(AppConfig.days(Int((Double(left) / 86_400).rounded(.up)), qualifier: "more"))"
        }
    }
}
