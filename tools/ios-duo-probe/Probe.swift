import UIKit
import WebKit

@main
final class App: UIResponder, UIApplicationDelegate {}

final class Scene: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
               options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: windowScene)
        self.window = window
        window.rootViewController = Reader()
        window.makeKeyAndVisible()
    }
}

final class Reader: UIViewController, WKNavigationDelegate {
    let webView = WKWebView()

    override func loadView() { view = webView }

    override func viewDidLoad() {
        super.viewDidLoad()
        webView.navigationDelegate = self
        let page = Bundle.main.url(forResource: "reader", withExtension: "html")!
        webView.loadFileURL(page, allowingReadAccessTo: page)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task {
            do {
                let script = Bundle.main.url(forResource: "check", withExtension: "js")!
                let js = try String(contentsOf: script, encoding: .utf8)
                let result = try await webView.callAsyncJavaScript(js, arguments: [:], in: nil, contentWorld: .page)
                try save(result as Any)
            } catch {
                try? save(["error": error.localizedDescription])
            }
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) {
        try? save(["error": error.localizedDescription])
    }

    private func save(_ value: Any) throws {
        let data = try JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: URL.documentsDirectory.appendingPathComponent("result.json"), options: .atomic)
    }
}
