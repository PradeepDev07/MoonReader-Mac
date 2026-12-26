import MoonReaderCore
import SwiftUI
import WebKit

struct EPUBReaderScreen: View {
    let book: BookRecord
    @State private var contents: EpubContents?
    @State private var selectedHref: String?
    @State private var errorMessage: String?

    var body: some View {
        Group {
            if let contents, let selectedHref {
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
                    EPUBWebView(filePath: book.filePath, resourcePath: selectedHref)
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

    func makeCoordinator() -> NavigationCoordinator {
        NavigationCoordinator()
    }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.preferences.javaScriptEnabled = false
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.setURLSchemeHandler(
            EPUBResourceSchemeHandler(filePath: filePath),
            forURLScheme: "moonreader-epub"
        )
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.setValue(false, forKey: "drawsBackground")
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        guard let url = Self.resourceURL(resourcePath) else { return }
        if webView.url != url {
            webView.load(URLRequest(url: url))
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
                    urlSchemeTask.didReceive(response)
                    urlSchemeTask.didReceive(Data(resource.bytes))
                    urlSchemeTask.didFinish()
                }
            } catch {
                DispatchQueue.main.async {
                    urlSchemeTask.didFailWithError(error)
                }
            }
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        // Resource reads are bounded and finish independently; WebKit discards
        // responses for requests it has cancelled.
    }
}

private enum EPUBResourceError: LocalizedError {
    case invalidURL

    var errorDescription: String? {
        "The EPUB resource URL is invalid."
    }
}
