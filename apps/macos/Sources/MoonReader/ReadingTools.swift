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

final class SpeechService: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    @Published private(set) var isSpeaking = false
    @Published private(set) var isPaused = false
    @Published private(set) var currentSnippet = ""
    @Published var rate: Double = 1.0
    @Published var selectedVoiceIdentifier: String = AVSpeechSynthesisVoice(language: "en-US")?.identifier ?? ""

    private let synthesizer = AVSpeechSynthesizer()
    private var chunks: [String] = []
    private var chunkIndex = 0

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    var availableVoices: [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices().sorted { $0.name < $1.name }
    }

    func speak(text: String) {
        stop()
        let prepared = Self.chunkText(text)
        guard !prepared.isEmpty else { return }
        chunks = prepared
        chunkIndex = 0
        isSpeaking = true
        isPaused = false
        enqueueCurrentChunk()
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

    func stop() {
        synthesizer.stopSpeaking(at: .immediate)
        chunks = []
        chunkIndex = 0
        isSpeaking = false
        isPaused = false
        currentSnippet = ""
    }

    private func enqueueCurrentChunk() {
        guard chunks.indices.contains(chunkIndex) else {
            stop()
            return
        }
        let chunk = chunks[chunkIndex]
        currentSnippet = String(chunk.prefix(120))
        let utterance = AVSpeechUtterance(string: chunk)
        if !selectedVoiceIdentifier.isEmpty,
           let voice = AVSpeechSynthesisVoice(identifier: selectedVoiceIdentifier) {
            utterance.voice = voice
        }
        let normalizedRate = Float(max(0.35, min(2.0, rate)))
        let defaultRate = AVSpeechUtteranceDefaultSpeechRate
        utterance.rate = max(
            AVSpeechUtteranceMinimumSpeechRate,
            min(AVSpeechUtteranceMaximumSpeechRate, defaultRate * normalizedRate)
        )
        synthesizer.speak(utterance)
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isSpeaking else { return }
            self.chunkIndex += 1
            self.enqueueCurrentChunk()
        }
    }

    static func chunkText(_ text: String, maxLength: Int = 650) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        var result: [String] = []
        var current = ""
        for sentence in trimmed.split(whereSeparator: { $0 == "\n" || $0 == "." || $0 == "!" || $0 == "?" }) {
            let piece = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
            if piece.isEmpty { continue }
            if current.count + piece.count + 2 > maxLength, !current.isEmpty {
                result.append(current)
                current = piece
            } else {
                current = current.isEmpty ? piece : current + ". " + piece
            }
        }
        if !current.isEmpty {
            result.append(current)
        }
        return result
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

private enum ReadingToolTab: String, CaseIterable, Identifiable {
    case speak = "Read Aloud"
    case dictionary = "Dictionary"
    case translate = "Translate"

    var id: String { rawValue }
}

struct ReadingToolsPopover: View {
    let fetchVisibleText: (@escaping (String) -> Void) -> Void
    let fetchSelection: (@escaping (String) -> Void) -> Void

    @StateObject private var speech = SpeechService()
    @StateObject private var translationSettings = TranslationSettingsStore()
    @State private var selectedTab: ReadingToolTab = .speak
    @State private var lookupTerm = ""
    @State private var dictionaryDefinition: String?
    @State private var translationInput = ""
    @State private var targetLanguage = "es"
    @State private var translatedOutput = ""
    @State private var translationError: String?
    @State private var isTranslating = false

    var body: some View {
        VStack(spacing: 10) {
            Picker("Tool", selection: $selectedTab) {
                ForEach(ReadingToolTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)

            switch selectedTab {
            case .speak:
                speakTab
            case .dictionary:
                dictionaryTab
            case .translate:
                translateTab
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
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button(speech.isSpeaking ? (speech.isPaused ? "Resume" : "Pause") : "Read Page") {
                    if speech.isSpeaking {
                        speech.togglePause()
                    } else {
                        fetchVisibleText { text in
                            speech.speak(text: text)
                        }
                    }
                }
                .buttonStyle(.borderedProminent)

                if speech.isSpeaking {
                    Button("Stop") {
                        speech.stop()
                    }
                }
                Spacer()
            }

            HStack {
                Text("Speed")
                Slider(value: $speech.rate, in: 0.5...1.8, step: 0.1)
                Text(String(format: "%.1fx", speech.rate))
                    .font(.caption.monospacedDigit())
                    .frame(width: 34)
            }

            Picker("Voice", selection: $speech.selectedVoiceIdentifier) {
                ForEach(speech.availableVoices.prefix(30), id: \.identifier) { voice in
                    Text("\(voice.name) (\(voice.language))").tag(voice.identifier)
                }
            }

            if !speech.currentSnippet.isEmpty {
                Text(speech.currentSnippet)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }
        }
    }

    private var dictionaryTab: some View {
        VStack(alignment: .leading, spacing: 8) {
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
        VStack(alignment: .leading, spacing: 8) {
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
