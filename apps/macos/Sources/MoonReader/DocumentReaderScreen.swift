import AppKit
import MoonReaderCore
import SwiftUI
import WebKit

struct DocumentReaderScreen: View {
    let book: BookRecord
    let onBackToLibrary: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("moonreader.defaultReaderTheme") private var defaultThemeRaw = "Light"
    @AppStorage("moonreader.defaultReaderLayout") private var defaultLayoutRaw = "Continuous"
    @AppStorage("moonreader.defaultReaderFontSize") private var defaultFontScale = 100

    @State private var rendered: RenderedDocument?
    @State private var errorMessage: String?
    @State private var appearance = EPUBReaderAppearance()
    @State private var hasLoadedPreferences = false
    @State private var showSidebar = false
    @State private var showSearchPopover = false
    @State private var showTypographyPopover = false
    @State private var typographyInitialTab = 0
    @State private var showToolsPopover = false

    @State private var searchQuery = ""
    @State private var activeSearchTarget: String?
    @State private var restoreAnchorID: String?
    @State private var restoreScrollFraction: Double = 0
    @State private var currentScrollFraction: Double = 0
    @State private var sessionStartedAt = Date()
    @State private var viewportWidth: CGFloat = 1140

    @StateObject private var bridge = DocumentWebBridge()
    @StateObject private var speech = SpeechService()
    @StateObject private var highlightStore: HighlightAppearanceStore

    init(book: BookRecord, onBackToLibrary: @escaping () -> Void) {
        self.book = book
        self.onBackToLibrary = onBackToLibrary
        _highlightStore = StateObject(wrappedValue: HighlightAppearanceStore(bookID: book.id))
    }

    private var sizeClass: ReaderSizeClass {
        ReaderSizeClass(width: viewportWidth)
    }

    private var isCompact: Bool {
        sizeClass == .compact
    }

    private var effectiveAppearance: EPUBReaderAppearance {
        var copy = appearance
        copy.layoutMode = appearance.effectiveLayoutMode(forWidth: viewportWidth)
        copy.isCompactViewport = isCompact
        return copy
    }

    var body: some View {
        GeometryReader { proxy in
            Group {
                if let rendered {
                    VStack(spacing: 0) {
                        controlsBar(rendered: rendered)
                        Divider()
                        HStack(spacing: 0) {
                            if showSidebar {
                                sidebar(rendered: rendered)
                                    .frame(
                                        minWidth: isCompact ? 190 : MoonReaderMetrics.readerSidebarMinWidth,
                                        idealWidth: isCompact ? 210 : MoonReaderMetrics.readerSidebarIdealWidth,
                                        maxWidth: isCompact ? 240 : MoonReaderMetrics.readerSidebarMaxWidth
                                    )
                                    .background(MoonReaderColors.sidebarSurface)
                                Divider()
                            }
                            ZStack {
                                ReflowableHTMLWebView(
                                    htmlBody: rendered.htmlBody,
                                    appearance: effectiveAppearance,
                                    restoreScrollFraction: restoreScrollFraction,
                                    anchorID: restoreAnchorID,
                                    searchQuery: activeSearchTarget,
                                    bridge: bridge,
                                    onScrollFractionChanged: { fraction in
                                        currentScrollFraction = fraction
                                        _ = try? saveReadingPosition(
                                            bookId: book.id,
                                            spineIndex: 0,
                                            chapterHref: "document",
                                            anchor: "",
                                            quote: "",
                                            scrollFraction: fraction
                                        )
                                    }
                                )

                                if appearance.brightness < 0.999 {
                                    Color.black
                                        .opacity(max(0, min(0.55, 1.0 - appearance.brightness)))
                                        .allowsHitTesting(false)
                                }
                            }
                        }

                        if speech.isSpeaking {
                            AudioPlaybackBar(
                                speech: speech,
                                chapterTitle: rendered.title ?? book.title,
                                isCompact: isCompact,
                                activeHighlightHex: highlightStore.activeAppearance.highlightHex,
                                onOpenHighlightSettings: {
                                    typographyInitialTab = 1
                                    showTypographyPopover = true
                                },
                                onStopAndClear: stopReadAloud
                            )
                        }

                        Divider()
                        ReaderFooterBar(
                            leadingText: [rendered.title ?? book.title, rendered.author ?? book.author]
                                .compactMap { $0 }
                                .filter { !$0.isEmpty }
                                .joined(separator: " · "),
                            detailItems: [
                                "\(Int((currentScrollFraction * 100).rounded()))% read",
                                book.format.displayName
                            ]
                        )
                    }
                } else if let errorMessage {
                    VStack(spacing: 0) {
                        ReaderToolbarBar {
                            ToolbarPillButton("Library", systemImage: "chevron.left", helpText: "Back to Library (Esc)") {
                                exitReader()
                            }
                            .keyboardShortcut(.escape, modifiers: [])
                        } center: {
                            Text(book.title).font(.headline).lineLimit(1)
                        } trailing: {
                            EmptyView()
                        }
                        Divider()
                        MoonReaderErrorState(
                            title: "Could Not Open Document",
                            message: errorMessage,
                            systemImage: "doc.text",
                            retryTitle: "Back to Library",
                            retryAction: exitReader
                        )
                    }
                } else {
                    MoonReaderLoadingState(message: "Rendering document…")
                }
            }
            .onAppear { viewportWidth = proxy.size.width }
            .onChange(of: proxy.size.width) { newWidth in viewportWidth = newWidth }
        }
        .navigationTitle(book.title)
        .onAppear {
            sessionStartedAt = Date()
            loadDocument()
        }
        .onDisappear {
            stopReadAloud()
            finishReadingSession()
        }
        .onChange(of: appearance) { newValue in
            guard hasLoadedPreferences else { return }
            _ = try? saveBookPreferences(prefs: newValue.toCorePreferences(bookId: book.id))
            syncHighlightStyleOnly()
        }
        .onChange(of: speech.activeHighlight) { newHighlight in
            if let newHighlight {
                applySpeechHighlight(newHighlight)
            } else if highlightStore.activeAppearance.clearHighlightOnStop {
                clearSpeechHighlight()
            }
        }
        .onChange(of: highlightStore.globalAppearance) { _ in syncHighlightStyleOnly() }
        .onChange(of: highlightStore.bookOverride) { _ in syncHighlightStyleOnly() }
    }

    @ViewBuilder
    private func controlsBar(rendered: RenderedDocument) -> some View {
        ReaderToolbarBar {
            if isCompact {
                ToolbarIconButton(
                    title: "Back to Library",
                    systemImage: "chevron.left",
                    helpText: "Back to Library (Esc)"
                ) {
                    exitReader()
                }
                .keyboardShortcut(.escape, modifiers: [])
            } else {
                ToolbarPillButton("Library", systemImage: "chevron.left", helpText: "Back to Library (Esc)") {
                    exitReader()
                }
                .keyboardShortcut(.escape, modifiers: [])
            }

            ToolbarIconButton(
                title: "Toggle Contents",
                systemImage: "sidebar.left",
                isActive: showSidebar,
                helpText: "Show or hide document sections"
            ) {
                showSidebar.toggle()
            }
        } center: {
            Picker("Layout Mode", selection: $appearance.layoutMode) {
                ForEach(EPUBLayoutMode.allCases) { mode in
                    if mode != .twoPage || sizeClass.allowsTwoPage {
                        Image(systemName: mode.symbol)
                            .help(mode.rawValue)
                            .accessibilityLabel(mode.rawValue)
                            .tag(mode)
                    }
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: sizeClass.allowsTwoPage ? 118 : 82)
            .help("Reading layout")
        } trailing: {
            ToolbarIconButton(
                title: speech.isSpeaking ? (speech.isPaused ? "Resume Read Aloud" : "Pause Read Aloud") : "Read Aloud",
                systemImage: speech.isSpeaking ? "speaker.wave.2.fill" : "speaker.wave.2",
                isActive: speech.isSpeaking,
                helpText: "Synchronized Read Aloud"
            ) {
                if speech.isSpeaking {
                    speech.togglePause()
                } else {
                    startReadAloud()
                }
            }

            ToolbarIconButton(
                title: "Find in Document",
                systemImage: "magnifyingglass",
                isActive: showSearchPopover,
                helpText: "Find in document (⌘F)"
            ) {
                showSearchPopover.toggle()
            }
            .keyboardShortcut("f", modifiers: [.command])
            .popover(isPresented: $showSearchPopover, arrowEdge: .bottom) {
                HStack(spacing: MoonReaderSpacing.sm) {
                    TextField("Find in document…", text: $searchQuery)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 210)
                        .onSubmit {
                            activeSearchTarget = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                    Button("Find") {
                        activeSearchTarget = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(MoonReaderSpacing.md)
            }

            ToolbarPillButton(
                "Aa",
                isActive: showTypographyPopover,
                helpText: "Theme, font, text size, spacing, and highlight settings"
            ) {
                typographyInitialTab = 0
                showTypographyPopover.toggle()
            }
            .popover(isPresented: $showTypographyPopover, arrowEdge: .bottom) {
                ReaderAppearancePopover(
                    appearance: $appearance,
                    showPublisherToggle: false,
                    highlightStore: highlightStore,
                    initialTab: typographyInitialTab
                )
            }

            Menu {
                Button("Dictionary & Translation…") {
                    showToolsPopover = true
                }
                Button("Highlight Appearance…") {
                    typographyInitialTab = 1
                    showTypographyPopover = true
                }
                Divider()
                Button("Smaller Text (⌘-)") {
                    appearance.fontScale = max(80, appearance.fontScale - 10)
                }
                .keyboardShortcut("-", modifiers: [.command])
                .disabled(appearance.fontScale <= 80)

                Button("Larger Text (⌘=)") {
                    appearance.fontScale = min(200, appearance.fontScale + 10)
                }
                .keyboardShortcut("=", modifiers: [.command])
                .disabled(appearance.fontScale >= 200)
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 13, weight: .medium))
                    .frame(minWidth: MoonReaderMetrics.controlMinHitSize, minHeight: MoonReaderMetrics.controlMinHitSize)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("More options")
            .accessibilityLabel("More options")
            .popover(isPresented: $showToolsPopover, arrowEdge: .bottom) {
                ReadingToolsPopover(
                    fetchVisibleText: { completion in
                        bridge.webView?.extractText(
                            script: "document.body ? document.body.innerText : ''",
                            completion: completion
                        )
                    },
                    fetchSelection: { completion in
                        bridge.webView?.extractText(
                            script: "window.getSelection ? window.getSelection().toString() : ''",
                            completion: completion
                        )
                    },
                    onStartSynchronizedReadAloud: {
                        showToolsPopover = false
                        startReadAloud()
                    }
                )
            }
        }
    }

    private func exitReader() {
        stopReadAloud()
        finishReadingSession()
        onBackToLibrary()
    }

    private func startReadAloud() {
        guard let webView = bridge.webView else { return }
        webView.evaluateJavaScript(
            EPUBSpeechScripts.extractChapterTextScript,
            in: nil,
            in: .defaultClient
        ) { result in
            guard case .success(let value) = result,
                  let dict = value as? [String: Any],
                  let text = dict["text"] as? String
            else { return }
            let visibleOffset = (dict["visibleOffset"] as? Int) ?? 0
            let segments = SpeechService.buildSentenceSegments(from: text)
            let startIdx = segments.firstIndex(where: { $0.endOffset > visibleOffset }) ?? 0
            DispatchQueue.main.async {
                self.speech.speak(segments: segments, startIndex: startIdx)
            }
        }
    }

    private func stopReadAloud() {
        let clearOnStop = highlightStore.activeAppearance.clearHighlightOnStop
        speech.stop()
        if clearOnStop {
            clearSpeechHighlight()
        }
    }

    private func applySpeechHighlight(_ highlight: SpeechHighlightRange) {
        guard let webView = bridge.webView else { return }
        let hl = highlightStore.activeAppearance
        let script = EPUBSpeechScripts.applyHighlightScript(
            startOffset: highlight.startOffset,
            endOffset: highlight.endOffset,
            backgroundCSS: hl.effectiveBackgroundCSS(),
            foregroundCSS: hl.resolvedForegroundHex(themeBackgroundHex: appearance.theme.colors.background),
            scrollIntoView: highlight.scrollIntoView,
            smoothScroll: !reduceMotion
        )
        webView.evaluateJavaScript(script, in: nil, in: .defaultClient) { _ in }
    }

    private func syncHighlightStyleOnly() {
        guard let webView = bridge.webView else { return }
        let hl = highlightStore.activeAppearance
        let script = EPUBSpeechScripts.updateHighlightStyleScript(
            backgroundCSS: hl.effectiveBackgroundCSS(),
            foregroundCSS: hl.resolvedForegroundHex(themeBackgroundHex: appearance.theme.colors.background)
        )
        webView.evaluateJavaScript(script, in: nil, in: .defaultClient) { _ in }
    }

    private func clearSpeechHighlight() {
        bridge.webView?.evaluateJavaScript(
            EPUBSpeechScripts.clearHighlightScript,
            in: nil,
            in: .defaultClient
        ) { _ in }
    }

    private func sidebar(rendered: RenderedDocument) -> some View {
        Group {
            if rendered.sections.isEmpty {
                MoonReaderEmptyState(
                    title: "No Sections",
                    systemImage: "list.bullet",
                    message: "No headings or sections detected in this document."
                )
            } else {
                List(Array(rendered.sections.enumerated()), id: \.offset) { _, section in
                    Button {
                        restoreAnchorID = String(section.href.dropFirst())
                    } label: {
                        Text(section.title)
                            .font(.subheadline)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .listStyle(.sidebar)
            }
        }
    }

    private func loadDocument() {
        if let prefs = try? getBookPreferences(bookId: book.id) {
            appearance = EPUBReaderAppearance(corePreferences: prefs)
        } else {
            appearance = EPUBReaderAppearance(
                defaultThemeRaw: defaultThemeRaw,
                defaultLayoutRaw: defaultLayoutRaw,
                defaultFontScale: defaultFontScale
            )
        }
        hasLoadedPreferences = true

        if let saved = try? getReadingPosition(bookId: book.id) {
            restoreScrollFraction = saved.scrollFraction
            currentScrollFraction = saved.scrollFraction
        }

        let path = book.filePath
        let format = book.format
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result {
                try renderDocumentHtml(filePath: path, format: format)
            }
            DispatchQueue.main.async {
                switch result {
                case .success(let doc):
                    self.rendered = doc
                    self.showSidebar = !doc.sections.isEmpty
                case .failure(let err):
                    self.errorMessage = String(describing: err)
                }
            }
        }
    }

    private func finishReadingSession() {
        let ended = Date()
        let startTs = Int64(sessionStartedAt.timeIntervalSince1970)
        let endTs = Int64(ended.timeIntervalSince1970)
        if endTs >= startTs {
            try? recordReadingSession(
                bookId: book.id,
                startedAt: startTs,
                endedAt: endTs,
                progressFraction: currentScrollFraction
            )
            sessionStartedAt = ended
        }
    }
}

private final class DocumentWebBridge: ObservableObject {
    weak var webView: WKWebView?
}

private struct ReflowableHTMLWebView: NSViewRepresentable {
    let htmlBody: String
    let appearance: EPUBReaderAppearance
    let restoreScrollFraction: Double
    let anchorID: String?
    let searchQuery: String?
    let bridge: DocumentWebBridge
    let onScrollFractionChanged: (Double) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            appearance: appearance,
            restoreScrollFraction: restoreScrollFraction,
            onScrollFractionChanged: onScrollFractionChanged
        )
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.userContentController.addUserScript(
            WKUserScript(
                source: appearance.styleInjectionScript,
                injectionTime: .atDocumentEnd,
                forMainFrameOnly: true,
                in: .defaultClient
            )
        )
        config.userContentController.addUserScript(
            WKUserScript(
                source: Self.scrollScript,
                injectionTime: .atDocumentEnd,
                forMainFrameOnly: true,
                in: .defaultClient
            )
        )
        config.userContentController.add(
            WeakScriptMessageHandler(delegate: context.coordinator),
            contentWorld: .defaultClient,
            name: "moonreaderDocScroll"
        )

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.underPageBackgroundColor = appearance.theme.nsBackgroundColor
        bridge.webView = webView
        webView.loadHTMLString(Self.wrapHTML(htmlBody), baseURL: nil)
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        let appearanceChanged = context.coordinator.appearance != appearance
        context.coordinator.appearance = appearance
        context.coordinator.onScrollFractionChanged = onScrollFractionChanged
        webView.underPageBackgroundColor = appearance.theme.nsBackgroundColor
        bridge.webView = webView

        if appearanceChanged {
            webView.evaluateJavaScript(appearance.styleInjectionScript, in: nil, in: .defaultClient) { _ in }
        }
        if let anchorID, context.coordinator.lastAnchorID != anchorID {
            context.coordinator.lastAnchorID = anchorID
            let lit = EPUBReaderAppearance.javascriptStringLiteral(anchorID)
            let script = "document.getElementById(\(lit))?.scrollIntoView({ behavior: 'smooth', block: 'start' });"
            webView.evaluateJavaScript(script, in: nil, in: .defaultClient) { _ in }
        }
        if let searchQuery, !searchQuery.isEmpty, context.coordinator.lastSearch != searchQuery {
            context.coordinator.lastSearch = searchQuery
            let lit = EPUBReaderAppearance.javascriptStringLiteral(searchQuery)
            let script = """
            (() => {
                const q = \(lit).toLowerCase();
                const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
                let node;
                while ((node = walker.nextNode())) {
                    const idx = (node.nodeValue || '').toLowerCase().indexOf(q);
                    if (idx !== -1) {
                        const range = document.createRange();
                        range.setStart(node, idx);
                        range.setEnd(node, idx + q.length);
                        const sel = window.getSelection();
                        sel.removeAllRanges();
                        sel.addRange(range);
                        node.parentElement?.scrollIntoView({ block: 'center' });
                        return;
                    }
                }
            })();
            """
            webView.evaluateJavaScript(script, in: nil, in: .defaultClient) { _ in }
        }
    }

    private static func wrapHTML(_ body: String) -> String {
        """
        <!DOCTYPE html>
        <html>
        <head>
        <meta charset="utf-8" />
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline'; script-src 'none'; connect-src 'none';" />
        <style>
            pre { white-space: pre-wrap; padding: 0.75rem; border-radius: 6px; background: rgba(128,128,128,0.12); }
            code { font-family: 'SF Mono', Menlo, monospace; font-size: 0.9em; }
            blockquote { border-left: 3px solid rgba(128,128,128,0.4); margin-left: 0; padding-left: 1rem; opacity: 0.9; }
        </style>
        </head>
        <body>\(body)</body>
        </html>
        """
    }

    private static let scrollScript = """
    (() => {
        let timer = null;
        window.addEventListener('scroll', () => {
            clearTimeout(timer);
            timer = setTimeout(() => {
                const maxScroll = Math.max(1, document.documentElement.scrollHeight - window.innerHeight);
                const fraction = Math.max(0, Math.min(1, window.scrollY / maxScroll));
                window.webkit.messageHandlers.moonreaderDocScroll.postMessage({ fraction });
            }, 250);
        }, { passive: true });
    })();
    """

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var appearance: EPUBReaderAppearance
        let restoreScrollFraction: Double
        var onScrollFractionChanged: (Double) -> Void
        var lastAnchorID: String?
        var lastSearch: String?
        private var didRestore = false

        init(
            appearance: EPUBReaderAppearance,
            restoreScrollFraction: Double,
            onScrollFractionChanged: @escaping (Double) -> Void
        ) {
            self.appearance = appearance
            self.restoreScrollFraction = restoreScrollFraction
            self.onScrollFractionChanged = onScrollFractionChanged
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            webView.evaluateJavaScript(appearance.styleInjectionScript, in: nil, in: .defaultClient) { _ in }
            if !didRestore && restoreScrollFraction > 0 {
                didRestore = true
                let script = "window.scrollTo(0, Math.max(0, document.documentElement.scrollHeight - window.innerHeight) * \(restoreScrollFraction));"
                webView.evaluateJavaScript(script, in: nil, in: .defaultClient) { _ in }
            }
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            if navigationAction.navigationType == .other {
                decisionHandler(.allow)
            } else {
                decisionHandler(.cancel)
            }
        }

        func userContentController(
            _ userContentController: WKUserContentController,
            didReceive message: WKScriptMessage
        ) {
            guard let dict = message.body as? [String: Any],
                  let fraction = dict["fraction"] as? Double
            else {
                return
            }
            onScrollFractionChanged(fraction)
        }
    }
}
