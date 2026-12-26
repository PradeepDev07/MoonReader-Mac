import AppKit
import MoonReaderCore
import SwiftUI
import WebKit

struct DocumentReaderScreen: View {
    let book: BookRecord
    @Environment(\.dismiss) private var dismiss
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
    @State private var showToolsPopover = false

    @State private var searchQuery = ""
    @State private var activeSearchTarget: String?
    @State private var restoreAnchorID: String?
    @State private var restoreScrollFraction: Double = 0
    @State private var currentScrollFraction: Double = 0
    @State private var sessionStartedAt = Date()
    @StateObject private var bridge = DocumentWebBridge()

    var body: some View {
        Group {
            if let rendered {
                VStack(spacing: 0) {
                    controlsBar(rendered: rendered)
                    Divider()
                    HStack(spacing: 0) {
                        if showSidebar {
                            sidebar(rendered: rendered)
                                .frame(
                                    minWidth: MoonReaderMetrics.readerSidebarMinWidth,
                                    idealWidth: MoonReaderMetrics.readerSidebarIdealWidth,
                                    maxWidth: MoonReaderMetrics.readerSidebarMaxWidth
                                )
                                .background(MoonReaderColors.sidebarSurface)
                            Divider()
                        }
                        ReflowableHTMLWebView(
                            htmlBody: rendered.htmlBody,
                            appearance: appearance,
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
                MoonReaderErrorState(
                    title: "Could Not Open Document",
                    message: errorMessage,
                    systemImage: "doc.text",
                    retryTitle: "Close",
                    retryAction: { dismiss() }
                )
            } else {
                MoonReaderLoadingState(message: "Rendering document…")
            }
        }
        .navigationTitle(book.title)
        .frame(
            minWidth: MoonReaderMetrics.readerSheetMinWidth,
            minHeight: MoonReaderMetrics.readerSheetMinHeight
        )
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Close") {
                    finishReadingSession()
                    dismiss()
                }
                .keyboardShortcut(.escape, modifiers: [])
            }
        }
        .onAppear {
            sessionStartedAt = Date()
            loadDocument()
        }
        .onDisappear(perform: finishReadingSession)
        .onChange(of: appearance) { newValue in
            guard hasLoadedPreferences else { return }
            _ = try? saveBookPreferences(prefs: newValue.toCorePreferences(bookId: book.id))
        }
    }

    @ViewBuilder
    private func controlsBar(rendered: RenderedDocument) -> some View {
        ReaderToolbarBar {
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
                    Image(systemName: mode.symbol)
                        .help(mode.rawValue)
                        .accessibilityLabel(mode.rawValue)
                        .tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 118)
            .help("Reading layout: Scroll, Single Page, or Two-Page Spread")
        } trailing: {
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

            ToolbarIconButton(
                title: "Reading Tools",
                systemImage: "speaker.wave.2",
                isActive: showToolsPopover,
                helpText: "Read aloud, offline dictionary, and translation"
            ) {
                showToolsPopover.toggle()
            }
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
                    }
                )
            }

            ToolbarPillButton(
                "Aa",
                isActive: showTypographyPopover,
                helpText: "Theme, font, text size, and spacing"
            ) {
                showTypographyPopover.toggle()
            }
            .popover(isPresented: $showTypographyPopover, arrowEdge: .bottom) {
                ReaderAppearancePopover(appearance: $appearance, showPublisherToggle: false)
            }

            Menu {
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
        }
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
