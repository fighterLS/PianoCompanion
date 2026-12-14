import SwiftUI
import WebKit

struct ScoreView: UIViewRepresentable {
    let xml: String
    let title: String
    let bottomClearance: Int
    let highlights: [String]
    let hand: HandMode
    let fingers: Bool
    let playing: Bool
    let onLoad: (ScoreData) -> Void
    let onError: () -> Void
    let onNote: (String) -> Void
    let onMeasure: (Int) -> Void
    let onBackgroundTap: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.add(context.coordinator, name: "score")
        let web = WKWebView(frame: .zero, configuration: configuration)
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.backgroundColor = .clear
        web.scrollView.decelerationRate = .normal
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.scrollView.alwaysBounceHorizontal = false
        web.navigationDelegate = context.coordinator
        context.coordinator.web = web
        if let url = Bundle.main.url(forResource: "score", withExtension: "html", subdirectory: "ScoreWeb") {
            web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        } else {
            DispatchQueue.main.async { onError() }
        }
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.updateMark()
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: "score")
        uiView.navigationDelegate = nil
        coordinator.web = nil
    }

    @MainActor
    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        var parent: ScoreView
        weak var web: WKWebView?
        private var loaded = false
        private var lastMark: String?

        init(_ parent: ScoreView) { self.parent = parent }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, let body = message.body as? [String: Any],
                  let kind = body["kind"] as? String else { return }
            switch kind {
            case "ready":
                web?.callAsyncJavaScript("await loadScore(xml, title)", arguments: ["xml": parent.xml, "title": parent.title], in: nil, in: .page) { [weak self] result in
                    guard let self, web != nil else { return }
                    if case .failure = result { parent.onError() }
                }
            case "loaded":
                guard let value = body["value"] as? String else {
                    parent.onError()
                    return
                }
                Task { [weak self] in
                    let data = await Task.detached(priority: .userInitiated) {
                        try? JSONDecoder().decode(ScoreData.self, from: Data(value.utf8))
                    }.value
                    guard let self, web != nil else { return }
                    guard let data else { parent.onError(); return }
                    loaded = true
                    parent.onLoad(data)
                    updateMark()
                }
            case "seekNote":
                if let value = body["value"] as? String { parent.onNote(value) }
            case "seekMeasure":
                if let value = body["value"] as? Int { parent.onMeasure(value) }
            case "backgroundTap":
                parent.onBackgroundTap()
            case "error":
                #if DEBUG
                print("Score error: \(body["value"] ?? "renderer was not loaded")")
                #endif
                parent.onError()
            default: break
            }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            parent.onError()
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            parent.onError()
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            decisionHandler(navigationAction.request.url?.isFileURL == true ? .allow : .cancel)
        }

        func updateMark() {
            guard loaded else { return }
            let mode = parent.hand == .both ? 0 : parent.hand == .right ? 1 : 2
            let key = "\(parent.highlights)|\(mode)|\(parent.fingers)|\(parent.bottomClearance)|\(parent.playing)"
            guard key != lastMark else { return }
            lastMark = key
            web?.callAsyncJavaScript("markState(ids, mode, fingers, clearance, playing)", arguments: [
                "ids": parent.highlights, "mode": mode, "fingers": parent.fingers,
                "clearance": parent.bottomClearance, "playing": parent.playing
            ], in: nil, in: .page, completionHandler: nil)
        }
    }
}
