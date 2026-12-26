import MoonReaderCore
import SwiftUI
import WebKit

enum EPUBReaderTheme: String, CaseIterable, Identifiable {
    case light = "Light"
    case sepia = "Sepia"
    case dark = "Dark"
    case highContrast = "High Contrast"

    var id: String { rawValue }

    var colors: (background: String, foreground: String, link: String) {
        switch self {
        case .light:
            return ("#ffffff", "#242424", "#245ea8")
        case .sepia:
            return ("#f4ecd8", "#433422", "#805b32")
        case .dark:
            return ("#1c1c1e", "#e7e2d8", "#d5ad75")
        case .highContrast:
            return ("#000000", "#ffffff", "#7cc4ff")
        }
    }

    var nsBackgroundColor: NSColor {
        switch self {
        case .light:
            return .white
        case .sepia:
            return NSColor(calibratedRed: 0.957, green: 0.925, blue: 0.847, alpha: 1)
        case .dark:
            return NSColor(calibratedWhite: 0.11, alpha: 1)
        case .highContrast:
            return .black
        }
    }
}

enum EPUBFontFamily: String, CaseIterable, Identifiable {
    case publisher = "Publisher"
    case serif = "Serif"
    case sans = "Sans"
    case mono = "Mono"

    var id: String { rawValue }

    var cssFontFamily: String? {
        switch self {
        case .publisher:
            return nil
        case .serif:
            return "'New York', 'Iowan Old Style', Georgia, serif"
        case .sans:
            return "-apple-system, BlinkMacSystemFont, 'SF Pro Text', sans-serif"
        case .mono:
            return "'SF Mono', Menlo, monospace"
        }
    }
}

enum EPUBPageWidth: String, CaseIterable, Identifiable {
    case narrow = "Narrow"
    case standard = "Standard"
    case wide = "Wide"

    var id: String { rawValue }

    var maxWidthCSS: String {
        switch self {
        case .narrow: return "36rem"
        case .standard: return "46rem"
        case .wide: return "62rem"
        }
    }
}

struct EPUBReaderAppearance: Equatable {
    var theme: EPUBReaderTheme = .light
    var fontFamily: EPUBFontFamily = .publisher
    var fontScale: Int = 100
    var lineSpacing: Double = 1.65
    var pageWidth: EPUBPageWidth = .standard

    var css: String {
        let colors = theme.colors
        let fontRule = fontFamily.cssFontFamily.map { "font-family: \($0) !important;" } ?? ""
        let lineHeight = String(format: "%.2f", lineSpacing)
        return """
        html, body {
            background: \(colors.background) !important;
            color: \(colors.foreground) !important;
            font-size: \(fontScale)% !important;
            line-height: \(lineHeight) !important;
            \(fontRule)
        }
        body {
            max-width: \(pageWidth.maxWidthCSS) !important;
            margin: 0 auto !important;
            padding: 1.5rem max(1.25rem, 4vw) !important;
            box-sizing: border-box !important;
        }
        p, li, blockquote, div, span {
            line-height: \(lineHeight) !important;
            \(fontRule)
        }
        a { color: \(colors.link) !important; }
        img, svg { max-width: 100% !important; height: auto !important; }
        """
    }

    var styleInjectionScript: String {
        let encodedCSS = Self.javascriptStringLiteral(css)
        return """
        (() => {
            const styleId = 'moonreader-reader-style';
            let style = document.getElementById(styleId);
            if (!style) {
                style = document.createElement('style');
                style.id = styleId;
                (document.head || document.documentElement).appendChild(style);
            }
            style.textContent = \(encodedCSS);
        })();
        """
    }

    static func javascriptStringLiteral(_ value: String) -> String {
        guard
            let data = try? JSONEncoder().encode(value),
            let encoded = String(data: data, encoding: .utf8)
        else {
            return "\"\""
        }
        return encoded
    }
}

struct EPUBReaderScreen: View {
    let book: BookRecord
    @Environment(\.dismiss) private var dismiss
    @State private var contents: EpubContents?
    @State private var selectedHref: String?
    @State private var errorMessage: String?
    @State private var appearance = EPUBReaderAppearance()
    @State private var showTOC = true
    @State private var showTypographyPopover = false

    private var currentChapterIndex: Int {
        contents?.readingOrder.firstIndex(where: { $0.href == selectedHref }) ?? 0
    }

    var body: some View {
        Group {
            if let contents, let chapterHref = selectedHref {
                VStack(spacing: 0) {
                    readerControls(contents: contents)
                    Divider()
                    HStack(spacing: 0) {
                        if showTOC && !contents.navigation.isEmpty {
                            List(contents.navigation, id: \.href) { item in
                                Button {
                                    selectedHref = item.href
                                } label: {
                                    Text(item.title)
                                        .fontWeight(item.href == selectedHref ? .semibold : .regular)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                            .frame(minWidth: 190, idealWidth: 230, maxWidth: 280)
                            Divider()
                        }
                        EPUBWebView(
                            filePath: book.filePath,
                            resourcePath: chapterHref,
                            appearance: appearance
                        )
                    }
                }
            } else if let errorMessage {
                VStack(spacing: 12) {
                    Image(systemName: "book.closed")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text("Could Not Open EPUB").font(.title2)
                    Text(errorMessage)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView("Opening book…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(book.title)
        .frame(minWidth: 760, minHeight: 520)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Close") {
                    dismiss()
                }
            }
        }
        .onAppear(perform: loadPackage)
    }

    @ViewBuilder
    private func readerControls(contents: EpubContents) -> some View {
        HStack(spacing: 12) {
            if !contents.navigation.isEmpty {
                Button {
                    showTOC.toggle()
                } label: {
                    Label("Contents", systemImage: "sidebar.left")
                }
                .help("Toggle table of contents")
            }

            Button {
                moveChapter(by: -1, contents: contents)
            } label: {
                Label("Previous", systemImage: "chevron.left")
            }
            .disabled(currentChapterIndex == 0)

            Text("Chapter \(currentChapterIndex + 1) of \(contents.readingOrder.count)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()

            Button {
                moveChapter(by: 1, contents: contents)
            } label: {
                Label("Next", systemImage: "chevron.right")
            }
            .disabled(currentChapterIndex >= contents.readingOrder.count - 1)

            Spacer()

            Picker("Theme", selection: $appearance.theme) {
                ForEach(EPUBReaderTheme.allCases) { theme in
                    Text(theme.rawValue).tag(theme)
                }
            }
            .labelsHidden()
            .frame(width: 125)

            Button {
                appearance.fontScale = max(80, appearance.fontScale - 10)
            } label: {
                Image(systemName: "textformat.size.smaller")
            }
            .help("Decrease text size")
            .disabled(appearance.fontScale <= 80)

            Text("\(appearance.fontScale)%")
                .font(.caption)
                .monospacedDigit()
                .frame(width: 42)

            Button {
                appearance.fontScale = min(200, appearance.fontScale + 10)
            } label: {
                Image(systemName: "textformat.size.larger")
            }
            .help("Increase text size")
            .disabled(appearance.fontScale >= 200)

            Button {
                showTypographyPopover.toggle()
            } label: {
                Label("Typography", systemImage: "textformat")
            }
            .help("Typography and layout settings")
            .popover(isPresented: $showTypographyPopover, arrowEdge: .bottom) {
                typographyPopover
            }
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    private var typographyPopover: some View {
        Form {
            Picker("Font", selection: $appearance.fontFamily) {
                ForEach(EPUBFontFamily.allCases) { family in
                    Text(family.rawValue).tag(family)
                }
            }
            Picker("Page Width", selection: $appearance.pageWidth) {
                ForEach(EPUBPageWidth.allCases) { width in
                    Text(width.rawValue).tag(width)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Line Spacing")
                    Spacer()
                    Text(String(format: "%.2f", appearance.lineSpacing))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Slider(value: $appearance.lineSpacing, in: 1.2...2.2, step: 0.05)
            }
        }
        .formStyle(.grouped)
        .frame(width: 280)
        .padding(8)
    }

    private func moveChapter(by offset: Int, contents: EpubContents) {
        let nextIndex = currentChapterIndex + offset
        guard contents.readingOrder.indices.contains(nextIndex) else { return }
        selectedHref = contents.readingOrder[nextIndex].href
    }

    private func loadPackage() {
        do {
            let package = try inspectEpub(filePath: book.filePath)
            contents = package
            selectedHref = package.readingOrder.first?.href
            if selectedHref == nil {
                errorMessage = "This EPUB does not contain a readable chapter."
            }
        } catch {
            errorMessage = String(describing: error)
        }
    }
}

private struct EPUBWebView: NSViewRepresentable {
    let filePath: String
    let resourcePath: String
    let appearance: EPUBReaderAppearance

    func makeCoordinator() -> NavigationCoordinator {
        NavigationCoordinator(appearance: appearance)
    }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false

        let userScript = WKUserScript(
            source: appearance.styleInjectionScript,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: false,
            in: .defaultClient
        )
        configuration.userContentController.addUserScript(userScript)
        configuration.setURLSchemeHandler(
            EPUBResourceSchemeHandler(filePath: filePath),
            forURLScheme: "moonreader-epub"
        )

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.underPageBackgroundColor = appearance.theme.nsBackgroundColor
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        let appearanceChanged = context.coordinator.appearance != appearance
        context.coordinator.appearance = appearance
        webView.underPageBackgroundColor = appearance.theme.nsBackgroundColor

        if let url = Self.resourceURL(resourcePath), webView.url != url {
            webView.load(URLRequest(url: url))
        } else if appearanceChanged {
            context.coordinator.applyAppearance(to: webView)
        }
    }

    private static func resourceURL(_ path: String) -> URL? {
        var components = URLComponents()
        components.scheme = "moonreader-epub"
        components.host = "book"
        components.path = "/" + path
        return components.url
    }

    final class NavigationCoordinator: NSObject, WKNavigationDelegate {
        var appearance: EPUBReaderAppearance

        init(appearance: EPUBReaderAppearance) {
            self.appearance = appearance
        }

        func applyAppearance(to webView: WKWebView) {
            webView.evaluateJavaScript(
                appearance.styleInjectionScript,
                in: nil,
                in: .defaultClient
            ) { _ in }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            applyAppearance(to: webView)
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            decisionHandler(
                navigationAction.request.url?.scheme == "moonreader-epub" ? .allow : .cancel
            )
        }
    }
}

private final class EPUBResourceSchemeHandler: NSObject, WKURLSchemeHandler {
    private let filePath: String
    private let taskLock = NSLock()
    private var activeTasks = Set<ObjectIdentifier>()

    init(filePath: String) {
        self.filePath = filePath
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard
            let url = urlSchemeTask.request.url,
            url.host == "book",
            let encodedPath = URLComponents(
                url: url,
                resolvingAgainstBaseURL: false
            )?.percentEncodedPath
        else {
            urlSchemeTask.didFailWithError(EPUBResourceError.invalidURL)
            return
        }

        let taskID = ObjectIdentifier(urlSchemeTask)
        taskLock.lock()
        activeTasks.insert(taskID)
        taskLock.unlock()

        let pathComponents = encodedPath
            .split(separator: "/", omittingEmptySubsequences: true)
            .map { String($0).removingPercentEncoding ?? "" }
        let memberPath = pathComponents.joined(separator: "/")

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let resource = try readEpubResource(
                    filePath: self.filePath,
                    memberPath: memberPath
                )
                let response = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: [
                        "Content-Type": resource.mediaType,
                        "X-Content-Type-Options": "nosniff",
                        "Content-Security-Policy": "default-src 'none'; img-src moonreader-epub: data:; style-src moonreader-epub: 'unsafe-inline'; font-src moonreader-epub:; script-src 'none'; connect-src 'none'; frame-src 'none'; object-src 'none'; base-uri 'none'; form-action 'none'"
                    ]
                )!
                DispatchQueue.main.async {
                    guard self.finishTask(taskID) else { return }
                    urlSchemeTask.didReceive(response)
                    urlSchemeTask.didReceive(Data(resource.bytes))
                    urlSchemeTask.didFinish()
                }
            } catch {
                DispatchQueue.main.async {
                    guard self.finishTask(taskID) else { return }
                    urlSchemeTask.didFailWithError(error)
                }
            }
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        taskLock.lock()
        activeTasks.remove(ObjectIdentifier(urlSchemeTask))
        taskLock.unlock()
    }

    private func finishTask(_ taskID: ObjectIdentifier) -> Bool {
        taskLock.lock()
        defer { taskLock.unlock() }
        return activeTasks.remove(taskID) != nil
    }
}

private enum EPUBResourceError: LocalizedError {
    case invalidURL

    var errorDescription: String? {
        "The EPUB resource URL is invalid."
    }
}
