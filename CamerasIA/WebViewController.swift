import UIKit
import WebKit
import UserNotifications

final class WebViewController: UIViewController, WKNavigationDelegate, WKUIDelegate {
    private static let host = "camerasia.com.br"
    private static let start = URL(string: "https://camerasia.com.br/app")!

    private var webView: WKWebView!
    private let offlineView = UIStackView()
    private var pushToken: String?
    private var pendingURL: URL?
    private var lastRegistration: Date?
    private var askedPermission = false

    private var deviceId: String {
        UIDevice.current.identifierForVendor?.uuidString ?? "ios-desconhecido"
    }
    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0.02, green: 0.05, blue: 0.10, alpha: 1)

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.applicationNameForUserAgent = "CamerasIAApp/ios \(appVersion)"

        webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        let refresh = UIRefreshControl()
        refresh.addTarget(self, action: #selector(reload), for: .valueChanged)
        webView.scrollView.refreshControl = refresh

        webView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            webView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        buildOfflineView()
        webView.load(URLRequest(url: pendingURL ?? Self.start))
        pendingURL = nil

        NotificationCenter.default.addObserver(self, selector: #selector(appBecameActive),
                                               name: UIApplication.didBecomeActiveNotification, object: nil)
    }

    func open(path: String) {
        guard let url = URL(string: path, relativeTo: Self.start)?.absoluteURL,
              url.scheme == "https", url.host == Self.host else { return }
        if isViewLoaded { webView.load(URLRequest(url: url)) } else { pendingURL = url }
    }

    // MARK: - Avisos (APNs)

    @objc private func appBecameActive() {
        // Se o usuário ligou os avisos em Ajustes, registra o aparelho de novo.
        registerForPushIfAllowed()
    }

    // Pede a permissão uma vez, depois que o usuário entrou (página que não é o login).
    private func askPermissionIfNeeded() {
        guard !askedPermission else { return }
        askedPermission = true
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .notDetermined else { self.registerForPushIfAllowed(); return }
            center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
                if granted { self.registerForPushIfAllowed() }
            }
        }
    }

    private func registerForPushIfAllowed() {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            switch settings.authorizationStatus {
            case .authorized, .provisional, .ephemeral:
                DispatchQueue.main.async { UIApplication.shared.registerForRemoteNotifications() }
            default: break
            }
        }
    }

    func pushTokenReceived(_ token: String) {
        pushToken = token
        lastRegistration = nil
        registerDeviceOnServer()
    }

    func pushFailed() {}

    // Mesmo contrato do app Android: o servidor guarda o aparelho quando /app recebe estes parâmetros.
    private func registerDeviceOnServer() {
        guard isViewLoaded, let token = pushToken, webView.url?.host == Self.host,
              !(webView.url?.path.hasPrefix("/login") ?? true) else { return }
        if let last = lastRegistration, Date().timeIntervalSince(last) < 300 { return }
        lastRegistration = Date()
        var c = URLComponents(string: "https://camerasia.com.br/app")!
        c.queryItems = [
            URLQueryItem(name: "app_source", value: "ios"),
            URLQueryItem(name: "app_version", value: appVersion),
            URLQueryItem(name: "device_id", value: deviceId),
            URLQueryItem(name: "native_token", value: token)
        ]
        guard let url = c.url?.absoluteString,
              let data = try? JSONSerialization.data(withJSONObject: [url]),
              let json = String(data: data, encoding: .utf8) else { return }
        webView.evaluateJavaScript("fetch(\(json)[0],{credentials:'include',redirect:'manual'}).catch(function(){})")
    }

    // MARK: - Navegação

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url,
              navigationAction.targetFrame?.isMainFrame ?? true else {
            decisionHandler(.allow); return
        }
        if url.scheme == "https" && url.host == Self.host {
            decisionHandler(.allow)
        } else if ["https", "mailto", "tel"].contains(url.scheme ?? "") {
            UIApplication.shared.open(url)
            decisionHandler(.cancel)
        } else {
            decisionHandler(url.scheme == "about" ? .allow : .cancel)
        }
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url {
            if url.host == Self.host { webView.load(URLRequest(url: url)) }
            else { UIApplication.shared.open(url) }
        }
        return nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        webView.scrollView.refreshControl?.endRefreshing()
        offlineView.isHidden = true
        if webView.url?.host == Self.host, !(webView.url?.path.hasPrefix("/login") ?? true) {
            askPermissionIfNeeded()
            registerDeviceOnServer()
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        webView.scrollView.refreshControl?.endRefreshing()
        if (error as NSError).code != NSURLErrorCancelled { offlineView.isHidden = false }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        webView.reload()
    }

    // MARK: - Alertas do site (sem isto o iOS os ignora)

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler() })
        present(alert, animated: true)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancelar", style: .cancel) { _ in completionHandler(false) })
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler(true) })
        present(alert, animated: true)
    }

    // MARK: - Sem internet

    private func buildOfflineView() {
        let label = UILabel()
        label.text = "Sem conexão com a internet."
        label.textColor = .white
        label.textAlignment = .center
        let button = UIButton(type: .system)
        button.setTitle("Tentar novamente", for: .normal)
        button.addTarget(self, action: #selector(reload), for: .touchUpInside)
        offlineView.axis = .vertical
        offlineView.spacing = 16
        offlineView.addArrangedSubview(label)
        offlineView.addArrangedSubview(button)
        offlineView.isHidden = true
        offlineView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(offlineView)
        NSLayoutConstraint.activate([
            offlineView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            offlineView.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])
    }

    @objc private func reload() {
        if webView.url == nil { webView.load(URLRequest(url: Self.start)) } else { webView.reload() }
    }
}
