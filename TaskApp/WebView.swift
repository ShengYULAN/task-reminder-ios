import SwiftUI
import WebKit
import Combine
import WidgetKit

private let appHost = "tasks.suixietai.dpdns.org"

final class WebViewModel: ObservableObject {
    @Published var isLoading = true
    @Published var loadError: String?
    @Published var showQuickAdd = false
    weak var webView: WKWebView?
    private var hasStartedLoad = false
    private var pendingPath: String?
    private var pendingTab: String?

    func attach(_ webView: WKWebView) {
        self.webView = webView
    }

    func loadInitialIfNeeded() {
        guard !hasStartedLoad else { return }
        hasStartedLoad = true
        let path = pendingPath ?? "/"
        pendingPath = nil
        load(path: path, tab: pendingTab)
    }

    func load(path: String, tab: String? = nil) {
        let normalized = path.hasPrefix("/") ? path : "/" + path
        guard let url = URL(string: "https://" + appHost + normalized) else { return }
        pendingTab = tab
        pendingPath = normalized
        guard let webView = webView else { return }
        pendingPath = nil
        loadError = nil
        isLoading = true
        webView.load(URLRequest(url: url))
    }

    func consumePendingTab() -> String? {
        let tab = pendingTab
        pendingTab = nil
        return tab
    }

    func retry() {
        if let webView = webView, webView.url != nil {
            loadError = nil
            isLoading = true
            webView.reload()
        } else {
            load(path: "/")
        }
    }

    /// 原生快速输入页创建任务后，让已经加载好的网页立刻重新拉一次任务列表
    func refreshAfterQuickAdd() {
        guard let webView = webView else { return }
        let js = """
        (function () {
          try { window.dispatchEvent(new Event('focus')); } catch (e) {}
          try { document.dispatchEvent(new Event('visibilitychange')); } catch (e) {}
        })();
        """
        webView.evaluateJavaScript(js, completionHandler: nil)
    }
}

struct RootView: View {
    @StateObject private var model = WebViewModel()
    @Environment(\.scenePhase) private var scenePhase
    @State private var quickAddToast: String?

    var body: some View {
        ZStack {
            Color("LaunchBackground")
                .ignoresSafeArea()

            WebViewContainer(model: model)
                .ignoresSafeArea()

            if model.isLoading && model.loadError == nil {
                ProgressView()
                    .controlSize(.large)
                    .tint(.secondary)
            }

            if let message = model.loadError {
                VStack(spacing: 14) {
                    Image(systemName: "wifi.exclamationmark")
                        .font(.system(size: 38, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text("暂时连不上任务服务")
                        .font(.headline)
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button {
                        model.retry()
                    } label: {
                        Label("重试", systemImage: "arrow.clockwise")
                            .font(.headline)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(24)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .padding(28)
            }

            if let toast = quickAddToast {
                VStack {
                    Text(toast)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 11)
                        .background(.regularMaterial, in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.06), lineWidth: 1))
                        .shadow(color: .black.opacity(0.12), radius: 12, y: 5)
                        .padding(.horizontal, 28)
                        .padding(.top, 10)
                    Spacer()
                }
                .transition(.move(edge: .top).combined(with: .opacity))
                .task(id: toast) {
                    try? await Task.sleep(nanoseconds: 2_400_000_000)
                    if Task.isCancelled { return }
                    withAnimation(.easeOut(duration: 0.2)) {
                        quickAddToast = nil
                    }
                }
            }
        }
        .onAppear {
            presentQuickAddIfNeeded()
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                presentQuickAddIfNeeded()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .tmOpenURL)) { note in
            if let path = note.userInfo?["url"] as? String {
                model.load(path: path)
            }
        }
        .onOpenURL { url in
            guard url.scheme?.lowercased() == "taskreminder" else { return }
            let destination = url.host?.lowercased() ?? ""
            if destination == "quick-add" {
                // 锁屏「快速新建」小组件：直接弹原生输入页，不等网页加载
                model.showQuickAdd = true
                return
            }
            if destination == "week" {
                // 一周任务小组件：打开 App 的「未完成」页（按截止/提醒时间排序，能看到整周任务）
                model.load(path: "/", tab: "open")
            } else {
                model.load(path: "/?view=today")
            }
        }
        .fullScreenCover(isPresented: $model.showQuickAdd) {
            QuickAddView { message in
                withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                    quickAddToast = message
                }
                model.refreshAfterQuickAdd()
                WidgetCenter.shared.reloadAllTimelines()
                Task { await NotificationManager.shared.syncFromServer(force: true) }
                Task { await TaskLiveActivityManager.shared.syncFromServer(force: true) }
            }
        }
    }

    /// 每次打开 App 或从后台回到前台，都直接弹出原生快速记一条页并自动弹键盘。
    private func presentQuickAddIfNeeded() {
        guard !model.showQuickAdd else { return }
        DispatchQueue.main.async {
            if !model.showQuickAdd {
                model.showQuickAdd = true
            }
        }
    }
}

struct WebViewContainer: UIViewRepresentable {
    @ObservedObject var model: WebViewModel

    func makeCoordinator() -> Coordinator {
        Coordinator(model: model)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.allowsInlineMediaPlayback = true
        // WKWebView 只有在 App-Bound Domains 模式下才暴露 Service Worker。
        // 配合 Info.plist 的 WKAppBoundDomains，网页外壳才能走 sw.js 的缓存优先策略。
        config.limitsNavigationsToAppBoundDomains = true

        let controller = config.userContentController
        controller.addUserScript(
            WKUserScript(source: Self.nativeBridgeJS, injectionTime: .atDocumentStart, forMainFrameOnly: true)
        )
        controller.add(WeakScriptMessageHandler(delegate: context.coordinator), name: "tmNative")

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.alwaysBounceVertical = true
        // 禁用双指缩放：网页的 user-scalable=no 在 WKWebView 中不一定生效
        webView.scrollView.pinchGestureRecognizer?.isEnabled = false
        webView.scrollView.minimumZoomScale = 1
        webView.scrollView.maximumZoomScale = 1
        webView.scrollView.bouncesZoom = false
        // 关闭网页前进/后退滑动手势，避免从左侧边缘右滑删除任务时被 WKWebView 截获
        webView.allowsBackForwardNavigationGestures = false
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear

        if #available(iOS 16.4, *) {
            webView.isInspectable = true
        }

        let refresh = UIRefreshControl()
        refresh.tintColor = UIColor.secondaryLabel
        refresh.addTarget(context.coordinator, action: #selector(Coordinator.handleRefresh(_:)), for: .valueChanged)
        webView.scrollView.refreshControl = refresh

        context.coordinator.webView = webView
        model.attach(webView)
        DispatchQueue.main.async {
            model.loadInitialIfNeeded()
        }
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        let model: WebViewModel
        weak var webView: WKWebView?

        init(model: WebViewModel) {
            self.model = model
        }

        @objc func handleRefresh(_ sender: UIRefreshControl) {
            webView?.reload()
        }

        // MARK: - WKNavigationDelegate

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            model.isLoading = true
            model.loadError = nil
        }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            // 内容一开始到达就收起居中的原生转圈，不要等全部资源加载完（冷启动时看起来像卡在加载中）
            model.isLoading = false
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            model.isLoading = false
            model.loadError = nil
            webView.scrollView.refreshControl?.endRefreshing()
            WidgetCenter.shared.reloadAllTimelines()
            applyPendingTabIfNeeded(webView)
            Task { await NotificationManager.shared.syncFromServer(force: false) }
            Task { await TaskLiveActivityManager.shared.syncFromServer(force: false) }
        }

        private func applyPendingTabIfNeeded(_ webView: WKWebView) {
            guard let tab = model.consumePendingTab() else { return }
            let selector: String
            switch tab {
            case "open":
                selector = "#tabOpen"
            case "done":
                selector = "#tabDone"
            default:
                selector = "#tabToday"
            }
            let js = """
            (function () {
              var selector = '\(selector)';
              var tries = 0;
              function check() {
                var hint = document.getElementById('loadingHint');
                var btn = document.querySelector(selector);
                var loaded = hint && hint.classList.contains('hidden');
                if (loaded && btn) { btn.click(); return; }
                tries += 1;
                if (tries < 50) { setTimeout(check, 150); }
              }
              setTimeout(check, 80);
            })();
            """
            webView.evaluateJavaScript(js, completionHandler: nil)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            handleLoadFailure(error)
        }

        func webView(
            _ webView: WKWebView,
            didFailProvisionalNavigation navigation: WKNavigation!,
            withError error: Error
        ) {
            handleLoadFailure(error)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            webView.reload()
        }

        private func handleLoadFailure(_ error: Error) {
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
                return
            }
            webView?.scrollView.refreshControl?.endRefreshing()
            model.isLoading = false
            model.loadError = nsError.localizedDescription
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            guard let url = navigationAction.request.url else {
                decisionHandler(.allow)
                return
            }
            if let scheme = url.scheme?.lowercased(), scheme != "http" && scheme != "https" {
                decisionHandler(.allow)
                return
            }
            if let host = url.host?.lowercased(), host == appHost {
                decisionHandler(.allow)
                return
            }
            if navigationAction.navigationType == .linkActivated {
                UIApplication.shared.open(url)
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        // MARK: - WKUIDelegate（网页里的 alert / confirm 要弹原生对话框）

        func webView(
            _ webView: WKWebView,
            runJavaScriptAlertPanelWithMessage message: String,
            initiatedByFrame frame: WKFrameInfo,
            completionHandler: @escaping () -> Void
        ) {
            let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "好", style: .default) { _ in completionHandler() })
            Self.topViewController()?.present(alert, animated: true)
        }

        func webView(
            _ webView: WKWebView,
            runJavaScriptConfirmPanelWithMessage message: String,
            initiatedByFrame frame: WKFrameInfo,
            completionHandler: @escaping (Bool) -> Void
        ) {
            let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in completionHandler(false) })
            alert.addAction(UIAlertAction(title: "确定", style: .default) { _ in completionHandler(true) })
            Self.topViewController()?.present(alert, animated: true)
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if let url = navigationAction.request.url {
                if let host = url.host?.lowercased(), host == appHost {
                    webView.load(navigationAction.request)
                } else {
                    UIApplication.shared.open(url)
                }
            }
            return nil
        }

        private static func topViewController() -> UIViewController? {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            let window = scenes.flatMap { $0.windows }.first { $0.isKeyWindow }
                ?? scenes.flatMap { $0.windows }.first
            var top = window?.rootViewController
            while let presented = top?.presentedViewController {
                top = presented
            }
            return top
        }

        // MARK: - WKScriptMessageHandler

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == "tmNative" else { return }
            if let body = message.body as? [String: Any], let type = body["type"] as? String {
                if type == "openQuickAdd" {
                    DispatchQueue.main.async {
                        self.model.showQuickAdd = true
                    }
                    return
                }
                if type == "dataChanged" {
                    WidgetCenter.shared.reloadAllTimelines()
                    Task { await NotificationManager.shared.scheduleSync() }
                    Task { @MainActor in TaskLiveActivityManager.shared.scheduleSync() }
                }
            }
        }
    }

    static let nativeBridgeJS = #"""
    (function () {
      window.__TM_NATIVE_APP__ = true;

      function post(type) {
        try {
          window.webkit.messageHandlers.tmNative.postMessage({ type: type });
        } catch (e) {}
      }

      // 在网页自己的 fetch 之前挂个钩子：
      // 1）任何改动或刷新任务列表后，让原生重排本地提醒；
      // 2）启动时先用上次缓存的任务 / 设置立刻渲染，消灭「加载中…」等待，再在后台拉最新数据无感替换。
      var origFetch = window.fetch ? window.fetch.bind(window) : null;
      var CACHE_PREFIX = 'tm.native.cache.v1:';
      var CACHE_PATHS = {
        '/api/tasks': true,
        '/api/status': true,
        '/api/settings': true,
        '/api/devices': true
      };
      var cacheServed = {};
      var freshRefreshScheduled = false;
      var freshTasksRequested = false;
      var freshRefreshAttempts = 0;

      function apiPath(input) {
        var raw = '';
        try { raw = typeof input === 'string' ? input : (input && input.url) || ''; } catch (e) {}
        try {
          var u = new URL(raw, location.href);
          if (u.origin !== location.origin) return '';
          return u.pathname;
        } catch (e) {
          return '';
        }
      }

      function readCache(path) {
        try {
          var raw = window.localStorage.getItem(CACHE_PREFIX + path);
          if (!raw) return null;
          JSON.parse(raw);
          return raw;
        } catch (e) {
          try { window.localStorage.removeItem(CACHE_PREFIX + path); } catch (e2) {}
          return null;
        }
      }

      function writeCache(path, text) {
        try { window.localStorage.setItem(CACHE_PREFIX + path, text); } catch (e) {}
      }

      function cacheResponse(text) {
        return new Response(text, {
          status: 200,
          statusText: 'OK',
          headers: { 'Content-Type': 'application/json; charset=utf-8' }
        });
      }

      function scheduleFreshRefresh() {
        if (freshRefreshScheduled) return;
        freshRefreshScheduled = true;
        // 等网页 startPolling() 挂好 focus 监听后再触发：重新走网络拉最新任务并替换缓存内容
        function poke() {
          if (freshTasksRequested || freshRefreshAttempts >= 6) return;
          freshRefreshAttempts += 1;
          try {
            window.dispatchEvent(new Event('focus'));
          } catch (e) {}
          setTimeout(poke, 400);
        }
        setTimeout(poke, 280);
      }

      if (origFetch) {
        window.fetch = function (input, init) {
          var url = '';
          var method = 'GET';
          try { url = typeof input === 'string' ? input : (input && input.url) || ''; } catch (e) {}
          try { method = String((init && init.method) || (input && input.method) || 'GET').toUpperCase(); } catch (e) {}
          var path = apiPath(input);
          var cacheable = method === 'GET' && !!path && !!CACHE_PATHS[path];

          if (cacheable && !cacheServed[path]) {
            cacheServed[path] = true;
            var cached = readCache(path);
            if (cached) {
              if (path === '/api/tasks') {
                // 列表先用缓存瞬间渲染；稍后通过 focus 事件拉真实数据更新界面和缓存
                scheduleFreshRefresh();
              } else {
                // 状态 / 设置 / 设备列表不阻塞界面：后台悄悄刷新，下次启动用上新值
                try {
                  origFetch(input, init).then(function (res) {
                    if (res && res.ok) {
                      res.clone().text().then(function (text) {
                        try { JSON.parse(text); writeCache(path, text); } catch (e) {}
                      }).catch(function () {});
                    }
                  }).catch(function () {});
                } catch (e) {}
              }
              return Promise.resolve(cacheResponse(cached));
            }
          }

          if (cacheable && path === '/api/tasks') {
            freshTasksRequested = true;
          }

          return origFetch(input, init).then(function (res) {
            try {
              if (cacheable && res && res.ok) {
                res.clone().text().then(function (text) {
                  try { JSON.parse(text); writeCache(path, text); } catch (e) {}
                }).catch(function () {});
              }
              if (url.indexOf('/api/') !== -1 && (method !== 'GET' || url.indexOf('/api/tasks') !== -1)) {
                post('dataChanged');
              }
            } catch (e) {}
            return res;
          });
        };
      }

      function installNativeStyle() {
        if (document.getElementById('tm-native-style')) return;
        var style = document.createElement('style');
        style.id = 'tm-native-style';
        // 原生 App 的通知由 iOS 本地通知负责，隐藏网页里「本设备推送」相关的提示
        style.textContent = '#notifyBanner{display:none!important;}';
        var head = document.head || document.documentElement;
        if (head) head.appendChild(style);
      }

      function hideWebPushCard() {
        var el = document.getElementById('notifyStatusText');
        if (el) {
          var card = el.closest ? el.closest('section') : null;
          if (card) card.style.display = 'none';
        }
        var guide = document.getElementById('installGuide');
        if (guide) guide.style.display = 'none';
      }

      function bootNativeUI() {
        installNativeStyle();
        hideWebPushCard();
        if (!window.__tmNativeObserver && window.MutationObserver && document.documentElement) {
          window.__tmNativeObserver = new MutationObserver(function () {
            installNativeStyle();
            hideWebPushCard();
          });
          window.__tmNativeObserver.observe(document.documentElement, { childList: true, subtree: true });
        }
      }

      if (document.readyState === 'loading') {
        document.addEventListener('DOMContentLoaded', bootNativeUI);
      } else {
        bootNativeUI();
      }
      window.tmNativeRefresh = function () { post('dataChanged'); };

      // 原生 App 里右上角箭头直接打开原生「快速记一条」页（支持相册、拍照和本地 OCR），
      // 不再展开网页版 AI 输入框。
      document.addEventListener('click', function (event) {
        var target = event.target;
        var trigger = target && target.closest ? target.closest('#aiSubmit') : null;
        if (!trigger) return;
        event.preventDefault();
        event.stopPropagation();
        if (event.stopImmediatePropagation) { event.stopImmediatePropagation(); }
        post('openQuickAdd');
      }, true);
    })();
    """#
}

final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var delegate: WKScriptMessageHandler?

    init(delegate: WKScriptMessageHandler) {
        self.delegate = delegate
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        delegate?.userContentController(userContentController, didReceive: message)
    }
}