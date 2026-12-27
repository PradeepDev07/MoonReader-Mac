import AppKit
import Charts
import MoonReaderCore
import SwiftUI
import UniformTypeIdentifiers

struct ReadingDayPoint: Identifiable, Equatable {
    let id: Int64
    let date: Date
    let shortLabel: String
    let fullDateLabel: String
    let totalSeconds: UInt64
    let minutes: Double
    let sessions: UInt64

    init(bucket: DailyReadingBucket, isLastBucket: Bool) {
        self.id = bucket.dayEpoch
        let date = Date(timeIntervalSince1970: TimeInterval(bucket.dayEpoch))
        self.date = date
        self.totalSeconds = bucket.totalSeconds
        self.minutes = Double(bucket.totalSeconds) / 60.0
        self.sessions = bucket.sessions

        let utc = TimeZone(secondsFromGMT: 0) ?? .current
        if isLastBucket {
            self.shortLabel = "Today"
        } else {
            let fmt = DateFormatter()
            fmt.timeZone = utc
            fmt.dateFormat = "E d"
            self.shortLabel = fmt.string(from: date)
        }

        let fullFmt = DateFormatter()
        fullFmt.timeZone = utc
        fullFmt.dateStyle = .medium
        fullFmt.timeStyle = .none
        self.fullDateLabel = fullFmt.string(from: date)
    }
}

enum ReadingStatisticsPresenter {
    static func dayPoints(from buckets: [DailyReadingBucket]) -> [ReadingDayPoint] {
        buckets.enumerated().map { idx, bucket in
            ReadingDayPoint(bucket: bucket, isLastBucket: idx == buckets.count - 1)
        }
    }

    static func fourteenDayTotalSeconds(_ buckets: [DailyReadingBucket]) -> UInt64 {
        buckets.reduce(0) { $0 + $1.totalSeconds }
    }

    static func activeDayCount(_ buckets: [DailyReadingBucket]) -> Int {
        buckets.filter { $0.totalSeconds > 0 }.count
    }

    static func completionRate(completed: Int, totalBooks: Int) -> Double {
        guard totalBooks > 0 else { return 0 }
        return min(1.0, max(0.0, Double(completed) / Double(totalBooks)))
    }
}

struct ReadingStatisticsView: View {
    let totalBooksCount: Int
    let finishedBooksCount: Int
    let summary: ReadingStatistics?
    let advanced: AdvancedReadingStats?

    private var dayPoints: [ReadingDayPoint] {
        ReadingStatisticsPresenter.dayPoints(from: advanced?.last14Days ?? [])
    }

    private var completedCount: Int {
        max(Int(summary?.booksCompleted ?? 0), finishedBooksCount)
    }

    private var startedCount: Int {
        Int(summary?.booksStarted ?? 0)
    }

    private var hasAnyReadingActivity: Bool {
        guard let summary else { return false }
        return summary.totalSessions > 0 || summary.totalReadingSeconds > 0 || summary.booksStarted > 0
    }

    var body: some View {
        Group {
            if !hasAnyReadingActivity && totalBooksCount == 0 {
                MoonReaderEmptyState(
                    title: "No Reading Statistics Yet",
                    systemImage: "chart.bar.xaxis",
                    message: "Import EPUBs and read to track daily time, streaks, and completion progress locally."
                )
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: MoonReaderSpacing.xl) {
                        headlineMetricsSection
                        activityChartSection
                        completionAndBreakdownSection
                    }
                    .frame(maxWidth: 920, alignment: .leading)
                    .padding(MoonReaderSpacing.xl)
                    .frame(maxWidth: .infinity, alignment: .center)
                }
                .background(MoonReaderColors.windowBackground)
            }
        }
        .navigationTitle("Statistics")
        .navigationSubtitle(hasAnyReadingActivity
                            ? "\(MoonReaderFormatters.readingDuration(seconds: summary?.totalReadingSeconds ?? 0)) total read"
                            : "Local reading insights")
    }

    private var headlineMetricsSection: some View {
        let stats = summary
        let avgSeconds = advanced?.averageSessionSeconds ?? 0
        let longestSeconds = advanced?.longestSessionSeconds ?? 0
        let todayDuration = MoonReaderFormatters.readingDuration(seconds: stats?.todayReadingSeconds ?? 0)

        return LazyVGrid(
            columns: [
                GridItem(.adaptive(minimum: 175, maximum: 260), spacing: MoonReaderSpacing.md)
            ],
            spacing: MoonReaderSpacing.md
        ) {
            EditorialMetricBlock(
                title: "Time Read",
                value: MoonReaderFormatters.readingDuration(seconds: stats?.totalReadingSeconds ?? 0),
                detail: "Today: \(todayDuration)",
                systemImage: "clock"
            )
            EditorialMetricBlock(
                title: "Completed",
                value: totalBooksCount > 0 ? "\(completedCount) of \(totalBooksCount)" : "\(completedCount)",
                detail: "\(startedCount) started",
                systemImage: "checkmark.circle"
            )
            EditorialMetricBlock(
                title: "Active Streak",
                value: "\(stats?.activeDaysStreak ?? 0)d",
                detail: "\(stats?.totalSessions ?? 0) sessions",
                systemImage: "flame"
            )
            EditorialMetricBlock(
                title: "Average Session",
                value: MoonReaderFormatters.readingDuration(seconds: avgSeconds),
                detail: "Longest: \(MoonReaderFormatters.readingDuration(seconds: longestSeconds))",
                systemImage: "speedometer"
            )
        }
    }

    @ViewBuilder
    private var activityChartSection: some View {
        let total14 = ReadingStatisticsPresenter.fourteenDayTotalSeconds(advanced?.last14Days ?? [])
        let activeDays = ReadingStatisticsPresenter.activeDayCount(advanced?.last14Days ?? [])

        VStack(alignment: .leading, spacing: MoonReaderSpacing.md) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Last 14 Days")
                        .font(MoonReaderTypography.listTitle)
                    Text("\(MoonReaderFormatters.readingDuration(seconds: total14)) across \(activeDays) active \(activeDays == 1 ? "day" : "days")")
                        .font(MoonReaderTypography.captionMeta)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            if dayPoints.isEmpty || total14 == 0 {
                Text("No reading sessions recorded in the past 14 days.")
                    .font(MoonReaderTypography.captionMeta)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 140, alignment: .center)
            } else {
                Chart(dayPoints) { point in
                    BarMark(
                        x: .value("Day", point.shortLabel),
                        y: .value("Minutes", point.minutes)
                    )
                    .foregroundStyle(point.totalSeconds > 0 ? Color.accentColor : MoonReaderColors.progressTrack)
                    .cornerRadius(4)
                    .accessibilityLabel("\(point.fullDateLabel)")
                    .accessibilityValue("\(MoonReaderFormatters.readingDuration(seconds: point.totalSeconds)), \(point.sessions) sessions")
                }
                .chartYAxis {
                    AxisMarks(position: .leading) { value in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                            .foregroundStyle(MoonReaderColors.hairlineBorder)
                        AxisValueLabel {
                            if let mins = value.as(Double.self) {
                                Text("\(Int(mins.rounded()))m")
                                    .font(MoonReaderTypography.numericCaption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .chartXAxis {
                    AxisMarks(values: dayPoints.enumerated().compactMap { idx, pt in
                        (idx == 0 || idx == 4 || idx == 9 || idx == dayPoints.count - 1) ? pt.shortLabel : nil
                    }) { value in
                        AxisValueLabel {
                            if let label = value.as(String.self) {
                                Text(label)
                                    .font(MoonReaderTypography.captionMeta)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .frame(height: 170)
            }
        }
        .padding(MoonReaderSpacing.lg)
        .background(
            RoundedRectangle(cornerRadius: MoonReaderMetrics.cornerMedium)
                .fill(MoonReaderColors.elevatedSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MoonReaderMetrics.cornerMedium)
                .stroke(MoonReaderColors.hairlineBorder, lineWidth: 0.75)
        )
    }

    private var completionAndBreakdownSection: some View {
        let rate = ReadingStatisticsPresenter.completionRate(completed: completedCount, totalBooks: totalBooksCount)
        let inProgressCount = max(0, startedCount - completedCount)
        let unreadCount = max(0, totalBooksCount - startedCount)

        return VStack(alignment: .leading, spacing: MoonReaderSpacing.md) {
            Text("Library Progress")
                .font(MoonReaderTypography.listTitle)

            VStack(alignment: .leading, spacing: MoonReaderSpacing.sm) {
                HStack {
                    Text("\(Int((rate * 100).rounded()))% of library completed")
                        .font(MoonReaderTypography.cardTitle)
                    Spacer()
                    Text("\(completedCount) finished · \(inProgressCount) reading · \(unreadCount) unread")
                        .font(MoonReaderTypography.numericCaption)
                        .foregroundStyle(.secondary)
                }

                ProgressView(value: rate)
                    .progressViewStyle(.linear)
            }
        }
        .padding(MoonReaderSpacing.lg)
        .background(
            RoundedRectangle(cornerRadius: MoonReaderMetrics.cornerMedium)
                .fill(MoonReaderColors.elevatedSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MoonReaderMetrics.cornerMedium)
                .stroke(MoonReaderColors.hairlineBorder, lineWidth: 0.75)
        )
    }
}

private struct EditorialMetricBlock: View {
    let title: String
    let value: String
    let detail: String
    let systemImage: String

    var body: some View {
        VStack(alignment: .leading, spacing: MoonReaderSpacing.xs) {
            Label(title, systemImage: systemImage)
                .font(MoonReaderTypography.captionMeta)
                .foregroundStyle(.secondary)
            Text(value)
                .font(MoonReaderTypography.screenTitle.monospacedDigit())
                .lineLimit(1)
            Text(detail)
                .font(MoonReaderTypography.numericCaption)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(MoonReaderSpacing.md)
        .background(
            RoundedRectangle(cornerRadius: MoonReaderMetrics.cornerMedium)
                .fill(MoonReaderColors.elevatedSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MoonReaderMetrics.cornerMedium)
                .stroke(MoonReaderColors.hairlineBorder, lineWidth: 0.75)
        )
        .accessibilityElement(children: .combine)
    }
}

enum SettingsCategory: String, CaseIterable, Identifiable {
    case general = "General"
    case reading = "Reading"
    case library = "Library"
    case privacy = "Network & Privacy"
    case backup = "Backup & Data"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .reading: "book"
        case .library: "books.vertical"
        case .privacy: "hand.raised"
        case .backup: "externaldrive"
        }
    }
}

struct SettingsView: View {
    let info: AppInfo
    var legacyHiddenBooksCount: Int = 0
    let onLibraryMutated: () -> Void

    @AppStorage("moonreader.appAppearance") private var appAppearanceRaw = AppAppearancePreference.system.rawValue
    @AppStorage("moonreader.libraryViewMode") private var defaultViewModeRaw = LibraryViewMode.grid.rawValue
    @AppStorage("moonreader.defaultReaderTheme") private var defaultReaderTheme = "Light"
    @AppStorage("moonreader.defaultReaderLayout") private var defaultReaderLayout = "Continuous"
    @AppStorage("moonreader.defaultReaderFontSize") private var defaultFontScale = 100

    @StateObject private var translationSettings = TranslationSettingsStore()
    @StateObject private var catalogSettings = CatalogNetworkSettingsStore()

    @State private var selectedCategory: SettingsCategory = .general
    @State private var backupNotice: (message: String, tone: NoticeTone)?
    @State private var libraryNotice: (message: String, tone: NoticeTone)?
    @State private var integrityReport: LibraryIntegrityReport?
    @State private var pendingRestoreURL: URL?
    @State private var isRestoreConfirmPresented = false

    var body: some View {
        VStack(spacing: 0) {
            categoryTabBar
            Divider()
            categoryForm
        }
        .background(MoonReaderColors.windowBackground)
        .navigationTitle("Settings")
        .confirmationDialog(
            "Restore Library Backup?",
            isPresented: $isRestoreConfirmPresented,
            titleVisibility: .visible
        ) {
            Button("Restore Backup", role: .destructive) {
                performConfirmedRestore()
            }
            Button("Cancel", role: .cancel) {
                pendingRestoreURL = nil
            }
        } message: {
            Text("MoonReader will save a pre-restore safety copy of your current SQLite catalog before restoring.")
        }
    }

    private var categoryTabBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: MoonReaderSpacing.xs) {
                ForEach(SettingsCategory.allCases) { category in
                    let isSelected = selectedCategory == category
                    Button {
                        selectedCategory = category
                    } label: {
                        Label(category.rawValue, systemImage: category.symbol)
                            .font(MoonReaderTypography.toolbarControl)
                            .padding(.horizontal, MoonReaderSpacing.md)
                            .padding(.vertical, MoonReaderSpacing.xs)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                    .background(
                        RoundedRectangle(cornerRadius: MoonReaderMetrics.cornerSmall)
                            .fill(isSelected ? MoonReaderColors.selectedFill : Color.clear)
                    )
                }
            }
            .padding(.horizontal, MoonReaderSpacing.lg)
            .padding(.vertical, MoonReaderSpacing.sm)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .background(.bar)
    }

    @ViewBuilder
    private var categoryForm: some View {
        switch selectedCategory {
        case .general:
            Form {
                Section("Appearance") {
                    Picker("Window Theme", selection: $appAppearanceRaw) {
                        ForEach(AppAppearancePreference.allCases) { pref in
                            Text(pref.rawValue).tag(pref.rawValue)
                        }
                    }
                    .pickerStyle(.segmented)
                    Text("Choose Light, Dark, or follow your macOS System appearance.")
                        .font(MoonReaderTypography.captionMeta)
                        .foregroundStyle(.secondary)
                }

                Section("Library Defaults") {
                    Picker("Default View Mode", selection: $defaultViewModeRaw) {
                        ForEach(LibraryViewMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode.rawValue)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Section("About MoonReader") {
                    LabeledContent("Application", value: info.name)
                    LabeledContent("Version", value: info.version)
                    LabeledContent("Storage", value: "Local-First SQLite")
                    Label("Core library engine active", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(MoonReaderColors.successTint)
                }
            }
            .formStyle(.grouped)

        case .reading:
            Form {
                Section("Default Reader Preferences") {
                    Picker("Reader Theme", selection: $defaultReaderTheme) {
                        Text("Light").tag("Light")
                        Text("Sepia").tag("Sepia")
                        Text("Dark").tag("Dark")
                        Text("High Contrast").tag("High Contrast")
                    }
                    Picker("Page Layout", selection: $defaultReaderLayout) {
                        Text("Scroll").tag("Continuous")
                        Text("Single Page").tag("Paginated")
                        Text("Two-Page").tag("Two-Page")
                    }
                    Stepper("Base Text Size: \(defaultFontScale)%", value: $defaultFontScale, in: 80...200, step: 10)
                    Text("Each EPUB remembers its own customized theme, font, spacing, brightness, and layout after opening.")
                        .font(MoonReaderTypography.captionMeta)
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)

        case .library:
            Form {
                Section("Catalog Health & File Relinking") {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Verify Library Integrity")
                            Text("Checks SQLite catalog health and verifies imported book file locations.")
                                .font(MoonReaderTypography.captionMeta)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Verify Integrity") {
                            runIntegrityCheck()
                        }
                    }

                    if let libraryNotice {
                        MoonReaderNoticeBanner(
                            systemImage: libraryNotice.tone == .error ? "exclamationmark.triangle" : "checkmark.shield",
                            message: libraryNotice.message,
                            tone: libraryNotice.tone
                        ) {
                            EmptyView()
                        }
                    }

                    if legacyHiddenBooksCount > 0 {
                        MoonReaderNoticeBanner(
                            systemImage: "archivebox",
                            message: "\(legacyHiddenBooksCount) legacy non-EPUB \(legacyHiddenBooksCount == 1 ? "entry is" : "entries are") hidden in EPUB-first mode; your database records and files remain untouched.",
                            tone: .info
                        ) {
                            EmptyView()
                        }
                    }

                    if let report = integrityReport, !report.missingBooks.isEmpty {
                        ForEach(report.missingBooks, id: \.bookId) { missing in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(missing.title)
                                        .font(MoonReaderTypography.cardTitle)
                                    Text(shortLocationLabel(for: missing.expectedPath))
                                        .font(MoonReaderTypography.captionMeta)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .help(missing.expectedPath)
                                }
                                Spacer()
                                Button("Locate File…") {
                                    relinkMissingBook(missing)
                                }
                                .controlSize(.small)
                            }
                        }
                    }
                }
            }
            .formStyle(.grouped)

        case .privacy:
            Form {
                Section("Offline-First Privacy") {
                    Label("No accounts, analytics, or background telemetry", systemImage: "checkmark.shield")
                    Label("EPUB scripts and external network requests are blocked", systemImage: "lock.shield")
                }

                Section("Online Catalogs (OPDS / Calibre)") {
                    Toggle(
                        "Allow explicit OPDS and Calibre catalog requests",
                        isOn: $catalogSettings.isExplicitNetworkEnabled
                    )
                    Text("Off by default. Connects only when you explicitly click Connect or Import in Online Catalogs.")
                        .font(MoonReaderTypography.captionMeta)
                        .foregroundStyle(.secondary)
                }

                Section("Optional Translation Service") {
                    Toggle(
                        "Allow explicit passage translation requests",
                        isOn: $translationSettings.isExplicitNetworkEnabled
                    )
                    TextField(
                        "Translation endpoint URL",
                        text: $translationSettings.endpointURLString,
                        prompt: Text("http://localhost:5000/translate")
                    )
                    .disabled(!translationSettings.isExplicitNetworkEnabled)
                    Text("Off by default. Reading, full-text search, and macOS Dictionary lookup work 100% offline.")
                        .font(MoonReaderTypography.captionMeta)
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)

        case .backup:
            Form {
                Section("Archive Backup & Restore (.mrbackup)") {
                    HStack(spacing: MoonReaderSpacing.md) {
                        Button("Create Backup…") {
                            createBackup()
                        }
                        .buttonStyle(.borderedProminent)

                        Button("Restore from Backup…") {
                            chooseBackupForRestore()
                        }
                    }

                    if let backupNotice {
                        MoonReaderNoticeBanner(
                            systemImage: backupNotice.tone == .error ? "exclamationmark.triangle" : "checkmark.circle",
                            message: backupNotice.message,
                            tone: backupNotice.tone
                        ) {
                            EmptyView()
                        }
                    }

                    Text("Backups bundle your catalog, bookmarks, reading history, and covers with BLAKE3 integrity verification. Restoring always writes a pre-restore safety snapshot first.")
                        .font(MoonReaderTypography.captionMeta)
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
        }
    }

    private func shortLocationLabel(for path: String) -> String {
        let url = URL(fileURLWithPath: path)
        let folder = url.deletingLastPathComponent().lastPathComponent
        let file = url.lastPathComponent
        return folder.isEmpty ? file : "\(folder)/\(file)"
    }

    private func createBackup() {
        let panel = NSSavePanel()
        panel.title = "Create Library Backup"
        panel.nameFieldStringValue = "MoonReader-Backup.mrbackup"
        panel.allowedContentTypes = [UTType(filenameExtension: "mrbackup") ?? .zip]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let summary = try createLibraryBackup(destinationPath: url.path)
            backupNotice = (
                "Backup saved: \(summary.bookCount) books and \(summary.coverCount) covers verified.",
                .info
            )
        } catch {
            backupNotice = ("Backup could not be created: \(MoonReaderErrorFormatter.message(for: error))", .error)
        }
    }

    private func chooseBackupForRestore() {
        let panel = NSOpenPanel()
        panel.title = "Restore Library Backup"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [UTType(filenameExtension: "mrbackup") ?? .zip]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        pendingRestoreURL = url
        isRestoreConfirmPresented = true
    }

    private func performConfirmedRestore() {
        guard let url = pendingRestoreURL else { return }
        pendingRestoreURL = nil
        do {
            let summary = try restoreLibraryBackup(archivePath: url.path)
            backupNotice = (
                "Restored \(summary.bookCount) books and \(summary.coverCount) covers. A pre-restore safety snapshot was saved.",
                .info
            )
            runIntegrityCheck()
            onLibraryMutated()
        } catch {
            backupNotice = ("Restore failed: \(MoonReaderErrorFormatter.message(for: error))", .error)
        }
    }

    private func runIntegrityCheck() {
        do {
            let report = try verifyLibraryIntegrity()
            integrityReport = report
            if !report.databaseOk {
                libraryNotice = ("Catalog database reported an integrity issue.", .error)
            } else if !report.missingBooks.isEmpty {
                let count = report.missingBooks.count
                libraryNotice = (
                    "\(count) \(count == 1 ? "book file was" : "book files were") moved or missing on disk.",
                    .warning
                )
            } else {
                libraryNotice = ("All \(report.totalBooks) cataloged books verified healthy.", .info)
            }
        } catch {
            libraryNotice = ("Integrity check failed: \(MoonReaderErrorFormatter.message(for: error))", .error)
        }
    }

    private func relinkMissingBook(_ missing: MissingBookEntry) {
        let panel = NSOpenPanel()
        panel.title = "Locate “\(missing.title)”"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let hasAccess = url.startAccessingSecurityScopedResource()
        defer {
            if hasAccess { url.stopAccessingSecurityScopedResource() }
        }
        do {
            let updated = try relinkBookFile(bookId: missing.bookId, newFilePath: url.path)
            if let bookmark = try? url.bookmarkData(
                options: [.withSecurityScope],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            ) {
                try? storeBookmark(bookId: updated.id, bookmarkData: bookmark.base64EncodedString())
            }
            runIntegrityCheck()
            onLibraryMutated()
        } catch {
            libraryNotice = ("Could not relink file: \(MoonReaderErrorFormatter.message(for: error))", .error)
        }
    }
}
