import AppKit
import MoonReaderCore
import SwiftUI
import UniformTypeIdentifiers

struct ReadingStatisticsView: View {
    let summary: ReadingStatistics?
    let advanced: AdvancedReadingStats?

    private var maxDailySeconds: UInt64 {
        max(1, advanced?.last14Days.map(\.totalSeconds).max() ?? 1)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: MoonReaderSpacing.xl) {
                if let stats = summary {
                    LazyVGrid(
                        columns: Array(repeating: GridItem(.flexible(), spacing: MoonReaderSpacing.md), count: 4),
                        spacing: MoonReaderSpacing.md
                    ) {
                        StatMetricTile(
                            title: "Books Started",
                            value: "\(stats.booksStarted)",
                            systemImage: "book"
                        )
                        StatMetricTile(
                            title: "Total Time",
                            value: MoonReaderFormatters.readingDuration(seconds: stats.totalReadingSeconds),
                            systemImage: "timer"
                        )
                        StatMetricTile(
                            title: "Daily Streak",
                            value: "\(stats.activeDaysStreak)d",
                            systemImage: "flame"
                        )
                        StatMetricTile(
                            title: "Sessions",
                            value: "\(stats.totalSessions)",
                            systemImage: "calendar"
                        )
                    }
                }

                if let advanced {
                    VStack(alignment: .leading, spacing: MoonReaderSpacing.md) {
                        HStack {
                            Text("Last 14 Days Activity")
                                .font(MoonReaderTypography.cardTitle)
                            Spacer()
                            HStack(spacing: MoonReaderSpacing.lg) {
                                Text("Avg: \(MoonReaderFormatters.readingDuration(seconds: advanced.averageSessionSeconds))")
                                Text("Longest: \(MoonReaderFormatters.readingDuration(seconds: advanced.longestSessionSeconds))")
                                Text("Completed: \(advanced.summary.booksCompleted)")
                            }
                            .font(MoonReaderTypography.numericCaption)
                            .foregroundStyle(.secondary)
                        }

                        HStack(alignment: .bottom, spacing: MoonReaderSpacing.sm) {
                            ForEach(Array(advanced.last14Days.enumerated()), id: \.offset) { idx, bucket in
                                VStack(spacing: MoonReaderSpacing.xxs) {
                                    let barHeight = max(6, CGFloat(bucket.totalSeconds) / CGFloat(maxDailySeconds) * 96)
                                    RoundedRectangle(cornerRadius: 4)
                                        .fill(bucket.totalSeconds > 0 ? Color.accentColor : MoonReaderColors.progressTrack)
                                        .frame(height: barHeight)
                                        .frame(maxWidth: .infinity)
                                        .help(MoonReaderFormatters.readingDuration(seconds: bucket.totalSeconds))

                                    Text(idx == 13 ? "Today" : "D-\(13 - idx)")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.tertiary)
                                }
                                .accessibilityElement(children: .combine)
                                .accessibilityLabel("Day \(idx + 1): \(MoonReaderFormatters.readingDuration(seconds: bucket.totalSeconds))")
                            }
                        }
                        .frame(height: 120, alignment: .bottom)
                    }
                    .padding(MoonReaderSpacing.lg)
                    .background(
                        RoundedRectangle(cornerRadius: MoonReaderMetrics.cornerMedium)
                            .fill(MoonReaderColors.subtleFill.opacity(0.65))
                    )

                    if !advanced.byFormat.isEmpty {
                        VStack(alignment: .leading, spacing: MoonReaderSpacing.sm) {
                            Text("Library by Format")
                                .font(MoonReaderTypography.cardTitle)
                            ForEach(advanced.byFormat, id: \.format) { item in
                                HStack {
                                    Label(item.format.displayName, systemImage: MoonReaderFormatters.symbol(for: item.format))
                                        .font(.subheadline)
                                    Spacer()
                                    Text("\(item.booksCount) \(item.booksCount == 1 ? "book" : "books")")
                                        .font(MoonReaderTypography.numericCaption)
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.vertical, MoonReaderSpacing.xxs)
                                Divider()
                            }
                        }
                        .padding(MoonReaderSpacing.lg)
                        .background(
                            RoundedRectangle(cornerRadius: MoonReaderMetrics.cornerMedium)
                                .fill(MoonReaderColors.subtleFill.opacity(0.65))
                        )
                    }
                } else if summary == nil {
                    MoonReaderEmptyState(
                        title: "No Reading Statistics Yet",
                        systemImage: "chart.bar.xaxis",
                        message: "Open a book and read to track daily time, streaks, and format breakdown locally."
                    )
                }
            }
            .padding(MoonReaderSpacing.xl)
        }
        .navigationTitle("Reading Statistics")
    }
}

enum SettingsCategory: String, CaseIterable, Identifiable {
    case general = "General"
    case appearance = "Appearance"
    case reading = "Reading"
    case library = "Library"
    case privacy = "Privacy"
    case translation = "Translation"
    case backup = "Backup & Restore"
    case about = "About"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .general: "gear"
        case .appearance: "paintbrush"
        case .reading: "book"
        case .library: "books.vertical"
        case .privacy: "hand.raised"
        case .translation: "character.book.closed"
        case .backup: "externaldrive"
        case .about: "info.circle"
        }
    }
}

struct SettingsView: View {
    let info: AppInfo
    let onLibraryMutated: () -> Void

    @AppStorage("moonreader.appAppearance") private var appAppearanceRaw = AppAppearancePreference.system.rawValue
    @AppStorage("moonreader.libraryViewMode") private var defaultViewModeRaw = LibraryViewMode.grid.rawValue
    @AppStorage("moonreader.defaultReaderTheme") private var defaultReaderTheme = "Light"
    @AppStorage("moonreader.defaultReaderLayout") private var defaultReaderLayout = "Continuous"
    @AppStorage("moonreader.defaultReaderFontSize") private var defaultFontScale = 100

    @StateObject private var translationSettings = TranslationSettingsStore()
    @StateObject private var catalogSettings = CatalogNetworkSettingsStore()

    @State private var selectedCategory: SettingsCategory = .general
    @State private var backupStatusMessage: String?
    @State private var integrityReport: LibraryIntegrityReport?
    @State private var pendingRestoreURL: URL?
    @State private var isRestoreConfirmPresented = false

    var body: some View {
        HStack(spacing: 0) {
            List(SettingsCategory.allCases, id: \.self, selection: $selectedCategory) { category in
                Label(category.rawValue, systemImage: category.symbol)
                    .tag(category)
            }
            .listStyle(.sidebar)
            .frame(width: 196)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: MoonReaderSpacing.lg) {
                    categoryContent
                }
                .frame(maxWidth: MoonReaderMetrics.settingsMaxContentWidth, alignment: .leading)
                .padding(MoonReaderSpacing.xl)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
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

    @ViewBuilder
    private var categoryContent: some View {
        switch selectedCategory {
        case .general:
            Form {
                Section("Application") {
                    LabeledContent("Product", value: info.name)
                    LabeledContent("Platform", value: info.platform)
                    LabeledContent("Storage Mode", value: "Local-First SQLite")
                }
                Section("Startup") {
                    Picker("Default Library Layout", selection: $defaultViewModeRaw) {
                        ForEach(LibraryViewMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode.rawValue)
                        }
                    }
                }
            }
            .formStyle(.grouped)

        case .appearance:
            Form {
                Section("Window Appearance") {
                    Picker("Theme", selection: $appAppearanceRaw) {
                        ForEach(AppAppearancePreference.allCases) { pref in
                            Text(pref.rawValue).tag(pref.rawValue)
                        }
                    }
                    .pickerStyle(.segmented)
                    Text("Choose Light, Dark, or match macOS System Settings.")
                        .font(MoonReaderTypography.captionMeta)
                        .foregroundStyle(.secondary)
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
                    Picker("Default Page Layout", selection: $defaultReaderLayout) {
                        Text("Continuous").tag("Continuous")
                        Text("Paginated").tag("Paginated")
                        Text("Two-Page").tag("Two-Page")
                    }
                    Stepper("Base Text Size: \(defaultFontScale)%", value: $defaultFontScale, in: 80...200, step: 10)
                    Text("Individual books remember their own customized theme, font, and layout after opening.")
                        .font(MoonReaderTypography.captionMeta)
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)

        case .library:
            Form {
                Section("Catalog Health & Relinking") {
                    HStack {
                        Button("Verify Integrity") {
                            runIntegrityCheck()
                        }
                        .accessibilityHint("Checks SQLite integrity and verifies imported book file paths.")
                        Spacer()
                    }
                    if let report = integrityReport {
                        LabeledContent(
                            "Database Status",
                            value: report.databaseOk ? "Healthy (\(report.totalBooks) books)" : report.integrityMessage
                        )
                        if !report.missingBooks.isEmpty {
                            ForEach(report.missingBooks, id: \.bookId) { missing in
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(missing.title).font(.subheadline.weight(.medium))
                                        Text(missing.expectedPath)
                                            .font(MoonReaderTypography.captionMeta)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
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
            }
            .formStyle(.grouped)

        case .privacy:
            Form {
                Section("Offline Guarantee") {
                    Label("No accounts, analytics, or telemetry", systemImage: "checkmark.shield")
                    Label("EPUB scripts and remote tracking assets are blocked", systemImage: "lock.shield")
                }
                Section("Online Catalogs (OPDS / Calibre)") {
                    Toggle(
                        "Allow explicit OPDS and Calibre network requests",
                        isOn: $catalogSettings.isExplicitNetworkEnabled
                    )
                    Text("Off by default. Requests execute only when you explicitly connect or download a book.")
                        .font(MoonReaderTypography.captionMeta)
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)

        case .translation:
            Form {
                Section("Optional Translation Network") {
                    Toggle(
                        "Allow explicit translation requests",
                        isOn: $translationSettings.isExplicitNetworkEnabled
                    )
                    TextField(
                        "Translation endpoint URL (e.g. http://localhost:5000/translate)",
                        text: $translationSettings.endpointURLString
                    )
                    Text("Disabled by default. Reading, search, and macOS Dictionary lookup work 100% offline.")
                        .font(MoonReaderTypography.captionMeta)
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)

        case .backup:
            Form {
                Section("Backup & Recovery (.mrbackup)") {
                    HStack(spacing: MoonReaderSpacing.md) {
                        Button("Create Backup…") {
                            createBackup()
                        }
                        .buttonStyle(.borderedProminent)

                        Button("Restore from Backup…") {
                            chooseBackupForRestore()
                        }
                    }
                    if let backupStatusMessage {
                        Text(backupStatusMessage)
                            .font(MoonReaderTypography.captionMeta)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    Text("Backups bundle your SQLite database, annotations, bookmarks, and covers with BLAKE3 verification. Restoring always writes a pre-restore safety snapshot first.")
                        .font(MoonReaderTypography.captionMeta)
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)

        case .about:
            Form {
                Section("About MoonReader Mac") {
                    LabeledContent("Version", value: info.version)
                    LabeledContent("Platform", value: info.platform)
                    Label("Rust core engine connected", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(MoonReaderColors.successTint)
                }
            }
            .formStyle(.grouped)
        }
    }

    private func createBackup() {
        let panel = NSSavePanel()
        panel.title = "Create Library Backup"
        panel.nameFieldStringValue = "MoonReader-Backup.mrbackup"
        panel.allowedContentTypes = [UTType(filenameExtension: "mrbackup") ?? .zip]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let summary = try createLibraryBackup(destinationPath: url.path)
            backupStatusMessage = "Backed up \(summary.bookCount) books and \(summary.coverCount) covers (BLAKE3: \(summary.databaseBlake3.prefix(12))…)."
        } catch {
            backupStatusMessage = "Backup failed: \(error.localizedDescription)"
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
            backupStatusMessage = "Restored \(summary.bookCount) books and \(summary.coverCount) covers. A pre-restore safety copy was saved."
            runIntegrityCheck()
            onLibraryMutated()
        } catch {
            backupStatusMessage = "Restore failed: \(error.localizedDescription)"
        }
    }

    private func runIntegrityCheck() {
        do {
            integrityReport = try verifyLibraryIntegrity()
        } catch {
            backupStatusMessage = "Integrity check failed: \(error.localizedDescription)"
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
            backupStatusMessage = "Relink failed: \(error.localizedDescription)"
        }
    }
}
