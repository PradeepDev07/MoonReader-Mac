import AVFoundation
import CoreServices
import Foundation
import SwiftUI
import WebKit

extension WKWebView {
    func extractText(script: String, completion: @escaping (String) -> Void) {
        evaluateJavaScript(script, in: nil, in: .defaultClient) { result in
            if case .success(let value) = result, let text = value as? String {
                completion(text)
            } else {
                completion("")
            }
        }
    }
}

enum SpeechHighlightMode: String, Codable, CaseIterable, Identifiable {
    case sentence = "Sentence"
    case word = "Word"

    var id: String { rawValue }
}

struct SpeechSentenceSegment: Identifiable, Equatable {
    let id: Int
    let text: String
    let startOffset: Int
    let endOffset: Int
}

struct SpeechHighlightRange: Equatable {
    let startOffset: Int
    let endOffset: Int
    let sentenceIndex: Int
    let scrollIntoView: Bool
}

final class SpeechService: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    static let speedPresets: [Double] = [0.75, 1.0, 1.25, 1.5, 1.75, 2.0]

    @Published private(set) var isSpeaking = false
    @Published private(set) var isPaused = false
    @Published private(set) var segments: [SpeechSentenceSegment] = []
    @Published private(set) var currentSegmentIndex = 0
    @Published private(set) var currentSnippet = ""
    @Published private(set) var activeHighlight: SpeechHighlightRange?
    @Published var autoScroll = true
    @Published var highlightMode: SpeechHighlightMode = .sentence
    @Published var rate: Double {
        didSet { defaults.set(rate, forKey: rateKey) }
    }
    @Published var selectedVoiceIdentifier: String {
        didSet { defaults.set(selectedVoiceIdentifier, forKey: voiceKey) }
    }

    var onChapterCompleted: (() -> Void)?

    private let defaults: UserDefaults
    private let rateKey = "moonreader.tts.rate"
    private let voiceKey = "moonreader.tts.voiceIdentifier"
    private let synthesizer = AVSpeechSynthesizer()
    private var currentUtterance: AVSpeechUtterance?
    private var isTransitioningUtterance = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let savedRate = defaults.double(forKey: rateKey)
        self.rate = savedRate > 0 ? savedRate : 1.0
        let savedVoice = defaults.string(forKey: voiceKey)
            ?? AVSpeechSynthesisVoice(language: "en-US")?.identifier
            ?? ""
        self.selectedVoiceIdentifier = savedVoice
        super.init()
        synthesizer.delegate = self
    }

    var availableVoices: [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices().sorted { $0.name < $1.name }
    }

    var currentVoiceLanguageSupported: Bool {
        guard !selectedVoiceIdentifier.isEmpty else { return true }
        return AVSpeechSynthesisVoice(identifier: selectedVoiceIdentifier) != nil
    }

    var progressFraction: Double {
        guard !segments.isEmpty else { return 0 }
        return Double(currentSegmentIndex + 1) / Double(segments.count)
    }

    func speak(text: String) {
        let built = Self.buildSentenceSegments(from: text)
        speak(segments: built, startIndex: 0)
    }

    func speak(segments newSegments: [SpeechSentenceSegment], startIndex: Int = 0) {
        stopInternal(clearSegments: false)
        guard !newSegments.isEmpty else {
            stop()
            return
        }
        segments = newSegments
        currentSegmentIndex = max(0, min(newSegments.count - 1, startIndex))
        isSpeaking = true
        isPaused = false
        enqueueCurrentSegment()
    }

    func togglePause() {
        guard isSpeaking else { return }
        if isPaused {
            synthesizer.continueSpeaking()
            isPaused = false
        } else {
            synthesizer.pauseSpeaking(at: .word)
            isPaused = true
        }
    }

    func stepSentence(by delta: Int) {
        guard isSpeaking, !segments.isEmpty else { return }
        let target = max(0, min(segments.count - 1, currentSegmentIndex + delta))
        stopInternal(clearSegments: false)
        currentSegmentIndex = target
        isSpeaking = true
        isPaused = false
        enqueueCurrentSegment()
    }

    func stop() {
        stopInternal(clearSegments: true)
    }

    func applyRate(_ newRate: Double) {
        rate = newRate
        if isSpeaking && !isPaused {
            let idx = currentSegmentIndex
            stopInternal(clearSegments: false)
            currentSegmentIndex = idx
            isSpeaking = true
            isPaused = false
            enqueueCurrentSegment()
        }
    }

    private func stopInternal(clearSegments: Bool) {
        isTransitioningUtterance = true
        currentUtterance = nil
        synthesizer.stopSpeaking(at: .immediate)
        isTransitioningUtterance = false
        if clearSegments {
            segments = []
            currentSegmentIndex = 0
            isSpeaking = false
            isPaused = false
            currentSnippet = ""
            activeHighlight = nil
        }
    }

    private func enqueueCurrentSegment() {
        guard segments.indices.contains(currentSegmentIndex) else {
            let finishedHandler = onChapterCompleted
            stop()
            finishedHandler?()
            return
        }
        let segment = segments[currentSegmentIndex]
        currentSnippet = String(segment.text.prefix(140))
        activeHighlight = SpeechHighlightRange(
            startOffset: segment.startOffset,
            endOffset: segment.endOffset,
            sentenceIndex: currentSegmentIndex,
            scrollIntoView: autoScroll
        )

        let utterance = AVSpeechUtterance(string: segment.text)
        if !selectedVoiceIdentifier.isEmpty,
           let voice = AVSpeechSynthesisVoice(identifier: selectedVoiceIdentifier) {
            utterance.voice = voice
        }
        let normalizedRate = Float(max(0.35, min(2.2, rate)))
        let defaultRate = AVSpeechUtteranceDefaultSpeechRate
        utterance.rate = max(
            AVSpeechUtteranceMinimumSpeechRate,
            min(AVSpeechUtteranceMaximumSpeechRate, defaultRate * normalizedRate)
        )
        currentUtterance = utterance
        synthesizer.speak(utterance)
    }

    func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        willSpeakRangeOfSpeechString characterRange: NSRange,
        utterance: AVSpeechUtterance
    ) {
        DispatchQueue.main.async { [weak self] in
            guard let self,
                  self.isSpeaking,
                  self.currentUtterance === utterance,
                  self.segments.indices.contains(self.currentSegmentIndex)
            else { return }

            guard self.highlightMode == .word else { return }
            let segment = self.segments[self.currentSegmentIndex]
            let wordStart = segment.startOffset + characterRange.location
            let wordEnd = min(segment.endOffset, wordStart + characterRange.length)
            if wordEnd > wordStart {
                self.activeHighlight = SpeechHighlightRange(
                    startOffset: wordStart,
                    endOffset: wordEnd,
                    sentenceIndex: self.currentSegmentIndex,
                    scrollIntoView: false
                )
            }
        }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        DispatchQueue.main.async { [weak self] in
            guard let self,
                  self.isSpeaking,
                  !self.isTransitioningUtterance,
                  self.currentUtterance === utterance
            else { return }

            if self.currentSegmentIndex + 1 < self.segments.count {
                self.currentSegmentIndex += 1
                self.enqueueCurrentSegment()
            } else {
                self.currentUtterance = nil
                self.onChapterCompleted?()
            }
        }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isTransitioningUtterance, self.currentUtterance === utterance else { return }
            self.currentUtterance = nil
            self.isSpeaking = false
            self.isPaused = false
        }
    }

    /// Build exact UTF-16 offset sentence segments matching DOM/NSString character positions.
    static func buildSentenceSegments(from text: String, maxSegmentUTF16Length: Int = 450) -> [SpeechSentenceSegment] {
        let ns = text as NSString
        guard ns.length > 0 else { return [] }

        var rawSpans: [(text: String, start: Int, end: Int)] = []
        ns.enumerateSubstrings(
            in: NSRange(location: 0, length: ns.length),
            options: [.bySentences]
        ) { _, substringRange, _, _ in
            guard substringRange.length > 0 else { return }
            var start = substringRange.location
            var end = substringRange.location + substringRange.length
            let ws = CharacterSet.whitespacesAndNewlines
            while start < end {
                let codeUnit = ns.character(at: start)
                if let scalar = UnicodeScalar(codeUnit), ws.contains(scalar) {
                    start += 1
                } else {
                    break
                }
            }
            while end > start {
                let codeUnit = ns.character(at: end - 1)
                if let scalar = UnicodeScalar(codeUnit), ws.contains(scalar) {
                    end -= 1
                } else {
                    break
                }
            }
            guard end > start else { return }
            let sub = ns.substring(with: NSRange(location: start, length: end - start))
            if end - start <= maxSegmentUTF16Length {
                rawSpans.append((sub, start, end))
            } else {
                var cursor = start
                while cursor < end {
                    let limit = min(end, cursor + maxSegmentUTF16Length)
                    var splitAt = limit
                    if limit < end {
                        let searchRange = NSRange(location: cursor, length: limit - cursor)
                        let spaceRange = ns.rangeOfCharacter(from: .whitespacesAndNewlines, options: .backwards, range: searchRange)
                        if spaceRange.location != NSNotFound && spaceRange.location > cursor + 40 {
                            splitAt = spaceRange.location
                        }
                    }
                    let slice = ns.substring(with: NSRange(location: cursor, length: splitAt - cursor))
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !slice.isEmpty {
                        rawSpans.append((slice, cursor, splitAt))
                    }
                    cursor = splitAt
                    while cursor < end,
                          let scalar = UnicodeScalar(ns.character(at: cursor)),
                          ws.contains(scalar) {
                        cursor += 1
                    }
                }
            }
        }

        return rawSpans.enumerated().map { index, span in
            SpeechSentenceSegment(
                id: index,
                text: span.text,
                startOffset: span.start,
                endOffset: span.end
            )
        }
    }

    static func chunkText(_ text: String, maxLength: Int = 650) -> [String] {
        buildSentenceSegments(from: text, maxSegmentUTF16Length: maxLength).map(\.text)
    }
}

enum OfflineDictionaryService {
    static func normalizeTerm(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
    }

    static func lookup(term raw: String) -> String? {
        let term = normalizeTerm(raw)
        guard !term.isEmpty else { return nil }
        let cfString = term as CFString
        let range = CFRangeMake(0, term.utf16.count)
        guard let definition = DCSCopyTextDefinition(nil, cfString, range)?.takeRetainedValue() else {
            return nil
        }
        let text = (definition as String).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}

final class TranslationSettingsStore: ObservableObject {
    private let defaults: UserDefaults
    private let enabledKey = "moonreader.explicitTranslationNetworkEnabled"
    private let endpointKey = "moonreader.translationEndpointURL"

    @Published var isExplicitNetworkEnabled: Bool {
        didSet { defaults.set(isExplicitNetworkEnabled, forKey: enabledKey) }
    }

    @Published var endpointURLString: String {
        didSet { defaults.set(endpointURLString, forKey: endpointKey) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.isExplicitNetworkEnabled = defaults.bool(forKey: enabledKey)
        self.endpointURLString = defaults.string(forKey: endpointKey) ?? ""
    }
}

enum TranslationAdapterError: LocalizedError, Equatable {
    case networkDisabled
    case invalidEndpoint
    case emptyInput
    case requestFailed(String)

    var errorDescription: String? {
        switch self {
        case .networkDisabled:
            return "Translation network access is off. Enable explicit translation in Settings first."
        case .invalidEndpoint:
            return "Enter a valid http:// or https:// translation endpoint URL in Settings."
        case .emptyInput:
            return "Select or enter text to translate."
        case .requestFailed(let reason):
            return "Translation failed: \(reason)"
        }
    }
}

enum TranslationAdapter {
    static func translate(
        text: String,
        targetLanguage: String,
        explicitNetworkEnabled: Bool,
        endpointURLString: String
    ) async throws -> String {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else {
            throw TranslationAdapterError.emptyInput
        }
        guard explicitNetworkEnabled else {
            throw TranslationAdapterError.networkDisabled
        }
        guard
            let url = URL(string: endpointURLString.trimmingCharacters(in: .whitespacesAndNewlines)),
            let scheme = url.scheme?.lowercased(),
            scheme == "http" || scheme == "https"
        else {
            throw TranslationAdapterError.invalidEndpoint
        }

        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let payload: [String: String] = [
            "q": cleaned,
            "source": "auto",
            "target": targetLanguage,
            "format": "text"
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw TranslationAdapterError.requestFailed("unexpected HTTP status")
        }
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let translated = json["translatedText"] as? String {
            return translated
        }
        throw TranslationAdapterError.requestFailed("missing translatedText in response")
    }
}

struct AudioPlaybackBar: View {
    @ObservedObject var speech: SpeechService
    let chapterTitle: String
    let isCompact: Bool
    let activeHighlightHex: String
    let onOpenHighlightSettings: () -> Void
    let onStopAndClear: () -> Void

    @State private var isCollapsed = false

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            if isCollapsed {
                HStack(spacing: MoonReaderSpacing.sm) {
                    Button {
                        speech.togglePause()
                    } label: {
                        Image(systemName: speech.isPaused ? "play.fill" : "pause.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .keyboardShortcut("p", modifiers: [.command, .shift])

                    Text(chapterTitle)
                        .font(MoonReaderTypography.captionMeta)
                        .lineLimit(1)

                    Spacer()

                    Text("\(speech.currentSegmentIndex + 1)/\(max(1, speech.segments.count))")
                        .font(MoonReaderTypography.numericCaption)
                        .foregroundStyle(.secondary)

                    Button {
                        isCollapsed = false
                    } label: {
                        Image(systemName: "chevron.up")
                    }
                    .buttonStyle(.borderless)
                    .help("Expand audio controls")

                    Button(action: onStopAndClear) {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(.borderless)
                    .help("Stop read aloud")
                }
                .padding(.horizontal, MoonReaderSpacing.lg)
                .padding(.vertical, MoonReaderSpacing.xs)
                .background(.bar)
            } else {
                VStack(spacing: MoonReaderSpacing.xs) {
                    ProgressView(value: speech.progressFraction)
                        .progressViewStyle(.linear)
                        .controlSize(.mini)

                    HStack(spacing: isCompact ? MoonReaderSpacing.xs : MoonReaderSpacing.md) {
                        ToolbarIconButton(
                            title: "Previous Sentence",
                            systemImage: "backward.frame.fill",
                            isDisabled: speech.currentSegmentIndex == 0,
                            helpText: "Previous sentence (⌘⇧←)"
                        ) {
                            speech.stepSentence(by: -1)
                        }
                        .keyboardShortcut(.leftArrow, modifiers: [.command, .shift])

                        Button {
                            speech.togglePause()
                        } label: {
                            Image(systemName: speech.isPaused ? "play.fill" : "pause.fill")
                                .frame(width: 24, height: 22)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .keyboardShortcut("p", modifiers: [.command, .shift])
                        .help(speech.isPaused ? "Resume Read Aloud (⌘⇧P)" : "Pause Read Aloud (⌘⇧P)")
                        .accessibilityLabel(speech.isPaused ? "Resume Read Aloud" : "Pause Read Aloud")

                        ToolbarIconButton(
                            title: "Next Sentence",
                            systemImage: "forward.frame.fill",
                            isDisabled: speech.currentSegmentIndex >= max(0, speech.segments.count - 1),
                            helpText: "Next sentence (⌘⇧→)"
                        ) {
                            speech.stepSentence(by: 1)
                        }
                        .keyboardShortcut(.rightArrow, modifiers: [.command, .shift])

                        ToolbarIconButton(
                            title: "Stop Read Aloud",
                            systemImage: "stop.fill",
                            helpText: "Stop playback"
                        ) {
                            onStopAndClear()
                        }

                        if !isCompact {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(chapterTitle)
                                    .font(.caption.weight(.semibold))
                                    .lineLimit(1)
                                Text("Sentence \(speech.currentSegmentIndex + 1) of \(max(1, speech.segments.count))")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: 220, alignment: .leading)
                        }

                        Spacer(minLength: MoonReaderSpacing.xs)

                        Menu {
                            ForEach(SpeechService.speedPresets, id: \.self) { speed in
                                Button {
                                    speech.applyRate(speed)
                                } label: {
                                    HStack {
                                        Text(Self.speedLabel(speed))
                                        if abs(speech.rate - speed) < 0.01 {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        } label: {
                            Text(Self.speedLabel(speech.rate))
                                .font(MoonReaderTypography.numericCaption)
                                .padding(.horizontal, MoonReaderSpacing.xs)
                                .padding(.vertical, 3)
                                .background(RoundedRectangle(cornerRadius: MoonReaderMetrics.cornerSmall).fill(MoonReaderColors.subtleFill))
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .help("Playback speed")

                        Menu {
                            Section("Highlight Mode") {
                                ForEach(SpeechHighlightMode.allCases) { mode in
                                    Button {
                                        speech.highlightMode = mode
                                    } label: {
                                        HStack {
                                            Text(mode.rawValue)
                                            if speech.highlightMode == mode {
                                                Image(systemName: "checkmark")
                                            }
                                        }
                                    }
                                }
                            }
                            Divider()
                            Toggle("Auto-Scroll Active Sentence", isOn: $speech.autoScroll)
                            Divider()
                            Menu("Voice") {
                                ForEach(speech.availableVoices.prefix(35), id: \.identifier) { voice in
                                    Button {
                                        speech.selectedVoiceIdentifier = voice.identifier
                                    } label: {
                                        HStack {
                                            Text("\(voice.name) (\(voice.language))")
                                            if speech.selectedVoiceIdentifier == voice.identifier {
                                                Image(systemName: "checkmark")
                                            }
                                        }
                                    }
                                }
                            }
                        } label: {
                            Image(systemName: "waveform.and.magnifyingglass")
                                .font(.system(size: 13))
                                .frame(minWidth: 26, minHeight: 26)
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .help("Voice and highlight options")

                        Button(action: onOpenHighlightSettings) {
                            Circle()
                                .fill(HighlightHexValidator.validate(activeHighlightHex).swatchColor)
                                .frame(width: 14, height: 14)
                                .overlay(Circle().stroke(MoonReaderColors.hairlineBorder, lineWidth: 1))
                        }
                        .buttonStyle(.borderless)
                        .help("Highlight Appearance settings")
                        .accessibilityLabel("Highlight Appearance settings")

                        Button {
                            isCollapsed = true
                        } label: {
                            Image(systemName: "chevron.down")
                                .font(.caption)
                        }
                        .buttonStyle(.borderless)
                        .help("Collapse audio bar")
                    }
                    .padding(.horizontal, MoonReaderSpacing.lg)
                    .padding(.bottom, MoonReaderSpacing.xs)
                }
                .background(.bar)
            }
        }
    }

    private static func speedLabel(_ speed: Double) -> String {
        if speed == 1.0 { return "1×" }
        if speed == 2.0 { return "2×" }
        if speed == 1.5 { return "1.5×" }
        return String(format: "%.2g×", speed)
    }
}

private extension HighlightHexValidator.ValidationResult {
    var swatchColor: Color {
        switch self {
        case .valid(_, let rgba): return rgba.swiftUIColor
        case .invalid: return HighlightPreset.softAmber.hexRGBAFallback
        }
    }
}

private extension HighlightPreset {
    var hexRGBAFallback: Color {
        Color(red: 0.42, green: 0.33, blue: 0.16)
    }
}

private enum ReadingToolTab: String, CaseIterable, Identifiable {
    case dictionary = "Dictionary"
    case translate = "Translate"
    case voice = "Read Aloud"

    var id: String { rawValue }
}

struct ReadingToolsPopover: View {
    let fetchVisibleText: (@escaping (String) -> Void) -> Void
    let fetchSelection: (@escaping (String) -> Void) -> Void
    var onStartSynchronizedReadAloud: (() -> Void)? = nil

    @StateObject private var fallbackSpeech = SpeechService()
    @StateObject private var translationSettings = TranslationSettingsStore()
    @State private var selectedTab: ReadingToolTab = .dictionary
    @State private var lookupTerm = ""
    @State private var dictionaryDefinition: String?
    @State private var translationInput = ""
    @State private var targetLanguage = "es"
    @State private var translatedOutput = ""
    @State private var translationError: String?
    @State private var isTranslating = false

    var body: some View {
        VStack(spacing: MoonReaderSpacing.sm) {
            Picker("Tool", selection: $selectedTab) {
                ForEach(ReadingToolTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)

            switch selectedTab {
            case .dictionary:
                dictionaryTab
            case .translate:
                translateTab
            case .voice:
                speakTab
            }
        }
        .padding(MoonReaderSpacing.md)
        .frame(width: 340)
        .onAppear {
            fetchSelection { selected in
                let trimmed = selected.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    lookupTerm = OfflineDictionaryService.normalizeTerm(trimmed)
                    dictionaryDefinition = OfflineDictionaryService.lookup(term: lookupTerm)
                    translationInput = trimmed
                }
            }
        }
    }

    private var speakTab: some View {
        VStack(alignment: .leading, spacing: MoonReaderSpacing.sm) {
            if let onStartSynchronizedReadAloud {
                Button("Start Synchronized Read Aloud") {
                    onStartSynchronizedReadAloud()
                }
                .buttonStyle(.borderedProminent)
                Text("Speaks from the active page or chapter and highlights each spoken sentence.")
                    .font(MoonReaderTypography.captionMeta)
                    .foregroundStyle(.secondary)
            } else {
                HStack {
                    Button(fallbackSpeech.isSpeaking ? (fallbackSpeech.isPaused ? "Resume" : "Pause") : "Read Page") {
                        if fallbackSpeech.isSpeaking {
                            fallbackSpeech.togglePause()
                        } else {
                            fetchVisibleText { text in
                                fallbackSpeech.speak(text: text)
                            }
                        }
                    }
                    .buttonStyle(.borderedProminent)

                    if fallbackSpeech.isSpeaking {
                        Button("Stop") {
                            fallbackSpeech.stop()
                        }
                    }
                    Spacer()
                }

                Picker("Speed", selection: $fallbackSpeech.rate) {
                    ForEach(SpeechService.speedPresets, id: \.self) { speed in
                        Text("\(speed, specifier: "%.2g")×").tag(speed)
                    }
                }

                Picker("Voice", selection: $fallbackSpeech.selectedVoiceIdentifier) {
                    ForEach(fallbackSpeech.availableVoices.prefix(30), id: \.identifier) { voice in
                        Text("\(voice.name) (\(voice.language))").tag(voice.identifier)
                    }
                }
            }
        }
    }

    private var dictionaryTab: some View {
        VStack(alignment: .leading, spacing: MoonReaderSpacing.sm) {
            HStack {
                TextField("Word to define (offline)…", text: $lookupTerm)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(runDictionaryLookup)
                Button("Define") {
                    runDictionaryLookup()
                }
            }

            ScrollView {
                if let dictionaryDefinition {
                    Text(dictionaryDefinition)
                        .font(.caption)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Text("Select a word in the book or type a term above to look up its definition offline using macOS Dictionary.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(height: 140)
        }
    }

    private var translateTab: some View {
        VStack(alignment: .leading, spacing: MoonReaderSpacing.sm) {
            TextField("Text to translate…", text: $translationInput)
                .textFieldStyle(.roundedBorder)

            HStack {
                Picker("Target", selection: $targetLanguage) {
                    Text("Spanish (es)").tag("es")
                    Text("French (fr)").tag("fr")
                    Text("German (de)").tag("de")
                    Text("Japanese (ja)").tag("ja")
                    Text("Hindi (hi)").tag("hi")
                }
                .frame(width: 150)
                Spacer()
                Button("Translate") {
                    runTranslation()
                }
                .disabled(isTranslating)
            }

            if !translationSettings.isExplicitNetworkEnabled {
                Text("Offline-first default: translation network access is disabled. Enable it explicitly in Settings if you configure an endpoint.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let translationError {
                Text(translationError)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            if !translatedOutput.isEmpty {
                Text(translatedOutput)
                    .font(.body)
                    .textSelection(.enabled)
                    .padding(MoonReaderSpacing.sm)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(MoonReaderColors.subtleFill)
                    .clipShape(RoundedRectangle(cornerRadius: MoonReaderMetrics.cornerSmall))
            }
        }
    }

    private func runDictionaryLookup() {
        dictionaryDefinition = OfflineDictionaryService.lookup(term: lookupTerm)
            ?? "No offline dictionary entry found for “\(lookupTerm)”."
    }

    private func runTranslation() {
        translationError = nil
        isTranslating = true
        let input = translationInput
        let target = targetLanguage
        let enabled = translationSettings.isExplicitNetworkEnabled
        let endpoint = translationSettings.endpointURLString
        Task {
            do {
                let output = try await TranslationAdapter.translate(
                    text: input,
                    targetLanguage: target,
                    explicitNetworkEnabled: enabled,
                    endpointURLString: endpoint
                )
                await MainActor.run {
                    isTranslating = false
                    translatedOutput = output
                }
            } catch {
                await MainActor.run {
                    isTranslating = false
                    translationError = error.localizedDescription
                }
            }
        }
    }
}
