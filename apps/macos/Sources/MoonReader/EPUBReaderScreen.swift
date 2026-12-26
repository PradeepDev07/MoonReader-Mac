import MoonReaderCore
import SwiftUI
import WebKit

struct EPUBReaderScreen: View {
    let book: BookRecord
    @State private var contents: EpubContents?
    @State private var selectedHref: String?
    @State private var errorMessage: String?
    @State private var fontScale = 100
    @State private var readerTheme = "Light"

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
                        if !contents.navigation.isEmpty {
                            List(contents.navigation, id: \.href) { item in
                                Button {
                                    selectedHref = item.href
                                } label: {
                                    Text(item.title)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                            .frame(minWidth: 190, idealWidth: 230, maxWidth: 280)
                        }
                        EPUBWebView(
                            filePath: book.filePath,
                            resourcePath: chapterHref,
                            fontScale: fontScale,
                            theme: readerTheme
                        )
                        .id("\(chapterHref)-\(fontScale)-\(readerTheme)")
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
        .onAppear(perform: loadPackage)
    }

    @ViewBuilder
    private func readerControls(contents: EpubContents) -> some View {
        HStack(spacing: 12) {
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

            Picker("Theme", selection: $readerTheme) {
                Text("Light").tag("Light")
                Text("Sepia").tag("Sepia")
                Text("Dark").tag("Dark")
            }
            .labelsHidden()
            .frame(width: 105)

            Button {
                fontScale = max(80, fontScale - 10)
            } label: {
                Image(systemName: "textformat.size.smaller")
            }
            .help("Decrease text size")
            .disabled(fontScale <= 80)

            Text("\(fontScale)%")
                .font(.caption)
                .monospacedDigit()
                .frame(width: 42)

            Button {
                fontScale = min(160, fontScale + 10)
            } label: {
                Image(systemName: "textformat.size.larger")
            }
            .help("Increase text size")
            .disabled(fontScale >= 160)
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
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
    let fontScale: Int
    let theme: String

    func makeCoordinator() -> NavigationCoordinator {
        NavigationCoordinator()
    }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false

        let style = Self.readerStyle(fontScale: fontScale, theme: theme)
        let styleScript = """
        (() => {
            const style = document.createElement('style');
            style.textContent = \(JSON.stringify(style));
            (document.head || document.documentElement).appendChild(style);
        })();
        """
        let userScript = WKUserScript(
            source: styleScript,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: false
        )
        configuration.userContentController.addUserScript(userScript)
        configuration.setURLSchemeHandler(
            EPUBResourceSchemeHandler(filePath: filePath),
            forURLScheme: "moonreader-epub"
        )

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.underPageBackgroundColor = Self.backgroundColor(for: theme)
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        guard let url = Self.resourceURL(resourcePath) else { return }
        if webView.url != url {
            webView.load(URLRequest(url: url))
        }
    }

    private static func readerStyle(fontScale: Int, theme: String) -> String {
        let colors: (background: String, foreground: String, link: String)
        switch theme {
        case "Sepia":
            colors = ("#f4ecd8", "#433422", "#805b32")
        case "Dark":
            colors = ("#1c1c1e", "#e7e2d8", "#d5ad75")
        default:
            colors = ("#ffffff", "#242424", "#245ea8")
        }
        return """
        html, body {
            background: \(colors.background) !important;
            color: \(colors.foreground) !important;
            font-size: \(fontScale)% !important;
            line-height: 1.65 !important;
        }
        body { padding: 1.5rem max(1rem, 5vw) !important; }
        p, li, blockquote, div { line-height: 1.65 !important; }
        a { color: \(colors.link) !important; }
        img, svg { max-width: 100% !important; height: auto !important; }
        """
    }

    private static func backgroundColor(for theme: String) -> NSColor {
        switch theme {
        case "Sepia": return NSColor(calibratedRed: 0.957, green: 0.925, blue: 0.847, alpha: 1)
        case "Dark": return NSColor(calibratedWhite: 0.11, alpha: 1)
        default: return .white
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
