//
//  EpicWebAuthView.swift
//  Mythic
//
//  Created by vapidinfinity (esi) on 11/10/24.
//

import SwiftUI
import WebKit
import SwiftyJSON
import OSLog

struct EpicWebAuthView: View {
    /// The page Epic bounces users through to mint a launcher authorization code.
    static let signInURL: URL = .init(string: "https://legendary.gl/epiclogin")!

    @ObservedObject var viewModel: EpicWebAuthViewModel

    @Bindable var gameListViewModel: GameListViewModel = .shared
    @Bindable var gameDataStore: GameDataStore = .shared

    @State private var isBlurred: Bool = false
    @State private var isWorking: Bool = false
    @State private var isSigninErrorPresented: Bool = false
    @State private var signInError: Error?
    @State private var authKey: String = .init()
    @State private var isManualCodeEntryPresented: Bool = false
    /// Presenting a sheet directly from an alert's action gets swallowed; wait for the alert to go.
    @State private var isManualCodeEntryQueued: Bool = false

    var body: some View {
        EpicInterceptorWebView(viewModel: viewModel,
                               isWebAuthViewBlurred: $isBlurred,
                               completion: { authKey = $0 })
            .blur(radius: (isBlurred || isWorking) ? 30 : 0)
            .onChange(of: authKey, { handleAuthKeyChange($1) })
            .onAppear {
                viewModel.signInSuccess = false
                viewModel.hasRetriedExpiredAuthorizationCode = false
                Task(priority: .userInitiated, operation: { try? await gameDataStore.refreshFromStorefronts() })
            }
            .onDisappear {
                authKey = .init()
                Task(priority: .userInitiated, operation: { try? await gameDataStore.refreshFromStorefronts() })
            }
            .alert(
                signInError?.localizedDescription ?? String(localized: "Unable to sign in to Epic Games."),
                isPresented: $isSigninErrorPresented,
                presenting: signInError
            ) { _ in
                Button("Try Again") {
                    retrySignIn()
                }

                Button("Enter Code Manually…") {
                    isManualCodeEntryQueued = true
                }

                Button("Cancel", role: .cancel) { }
            } message: { error in
                if let suggestion = (error as? LocalizedError)?.recoverySuggestion {
                    Text(suggestion)
                }
            }
            .onChange(of: isSigninErrorPresented) { _, isPresented in
                guard !isPresented, isManualCodeEntryQueued else { return }
                isManualCodeEntryQueued = false
                isManualCodeEntryPresented = true
            }
            .sheet(isPresented: $isManualCodeEntryPresented) {
                ManualAuthorizationCodeEntryView { code in
                    isManualCodeEntryPresented = false
                    authKey = code
                }
            }
            // This window is a hand-built NSWindow hosting a SwiftUI view, with no NSToolbar —
            // so '.toolbar' content is silently dropped. The escape hatch has to live in the view
            // itself, or a user whose sign-in fails quietly has no way to reach it.
            .overlay(alignment: .bottom) { troubleSigningInBar }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    if isWorking {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Menu("Trouble signing in?", systemImage: "questionmark.circle") {
                            Button("Enter Code Manually…", systemImage: "keyboard") {
                                isManualCodeEntryPresented = true
                            }

                            Button("Reload Sign-In Page", systemImage: "arrow.clockwise") {
                                retrySignIn()
                            }

                            Divider()

                            Button("Sign In Using Your Web Browser", systemImage: "safari") {
                                NSWorkspace.shared.open(Self.signInURL)
                                isManualCodeEntryPresented = true
                            }
                        }
                        .labelStyle(.iconOnly)
                    }
                }
            }
    }

    /// An always-present way out, for when interception fails without saying anything.
    private var troubleSigningInBar: some View {
        HStack(spacing: 8) {
            Button("Enter code manually…", systemImage: "keyboard") {
                isManualCodeEntryPresented = true
            }

            Button("Reload", systemImage: "arrow.clockwise") {
                retrySignIn()
            }

            Button("Open in browser", systemImage: "safari") {
                NSWorkspace.shared.open(Self.signInURL)
                isManualCodeEntryPresented = true
            }
        }
        .buttonStyle(.borderless)
        .font(.caption)
        .labelStyle(.titleAndIcon)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(.regularMaterial, in: .capsule)
        .overlay(Capsule().stroke(.quaternary))
        .padding(.bottom, 12)
        .opacity(isWorking ? 0 : 1)
        .help("Use these if the sign-in page doesn't complete on its own.")
    }

    /// Starts the sign-in over at the user's request, with a fresh code.
    private func retrySignIn() {
        // an explicit retry earns a further automatic one, should Epic reject that code too
        viewModel.hasRetriedExpiredAuthorizationCode = false
        viewModel.reloadSignInPage()
    }

    private func handleAuthKeyChange(_ newAuthKey: String) {
        guard !newAuthKey.isEmpty else { return }
        isWorking = true // no animation

        Task {
            do {
                try await Legendary.signIn(authKey: newAuthKey)
                viewModel.signInSuccess = true
                viewModel.closeSignInWindow()
            } catch {
                // a code Epic has already consumed (or that sat unused for too long) is recoverable
                // without troubling the user — request a fresh one and try once more.
                if case .expiredAuthorizationCode = (error as? Legendary.SignInError)?.reason,
                   !viewModel.hasRetriedExpiredAuthorizationCode {
                    viewModel.hasRetriedExpiredAuthorizationCode = true
                    Logger.app.notice("Epic Games rejected an expired authorization code; requesting a new one.")

                    authKey = .init() // permit the same code to be resubmitted later
                    withAnimation { isWorking = false }
                    viewModel.reloadSignInPage()
                    return
                }

                signInError = error
                isSigninErrorPresented = true
            }

            // reset so that resubmitting an identical code still registers as a change
            authKey = .init()
            withAnimation { isWorking = false }
        }
    }
}

// MARK: - Manual authorization code entry

/// A fallback for when Mythic can't intercept the authorization code itself.
///
/// Epic's sign-in page has repeatedly changed shape, and its codes are single-use and short-lived.
/// When interception fails, the code is still right there on screen — so let the user hand it over
/// directly rather than leaving them stuck with a page full of JSON and nowhere to put it.
struct ManualAuthorizationCodeEntryView: View {
    @Environment(\.dismiss) private var dismiss

    let completion: (String) -> Void

    @State private var input: String = .init()

    private var extractedCode: String? {
        Legendary.extractAuthorizationCode(from: input)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Enter your Epic Games authorization code")
                .font(.title3.bold())

            Text("""
                Sign in at legendary.gl/epiclogin in your web browser. \
                Epic will show a page of text containing an "authorizationCode" — \
                paste that code, or the whole page of text, below.
                """)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            TextEditor(text: $input)
                .font(.body.monospaced())
                .frame(minHeight: 90)
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(.quinary)
                )
                .overlay(alignment: .topLeading) {
                    if input.isEmpty {
                        Text(verbatim: "authorizationCode")
                            .font(.body.monospaced())
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 14)
                            .allowsHitTesting(false)
                    }
                }

            if !input.isEmpty, extractedCode == nil {
                Label("No authorization code found in what you pasted.", systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            HStack {
                Button("Open Epic Games Sign-In", systemImage: "safari") {
                    NSWorkspace.shared.open(EpicWebAuthView.signInURL)
                }

                Spacer()

                Button("Cancel", role: .cancel) { dismiss() }

                Button("Sign In") {
                    guard let extractedCode else { return }
                    completion(extractedCode)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(extractedCode == nil)
            }
        }
        .padding()
        .frame(width: 440)
    }
}

// MARK: - View model

final class EpicWebAuthViewModel: NSObject, ObservableObject, NSWindowDelegate, @unchecked Sendable {
    public static let shared = EpicWebAuthViewModel()
    @Published var signInSuccess = false

    /// Bumped to ask the embedded web view to load a fresh sign-in page, and with it a fresh code.
    @Published fileprivate var signInPageReloadToken: UUID = .init()

    /// Tracked here rather than in view state, so it survives the view being re-evaluated.
    fileprivate var hasRetriedExpiredAuthorizationCode: Bool = false

    // FIXME: nonfunctional
    @Published var isEpicSignInWindowVisible: Bool = false

    // Keep a strong reference to the sign-in window
    private var epicSignInWindow: NSWindow?

    private override init() {
        super.init()
    }

    /// Discards the current page and requests a new authorization code from Epic.
    func reloadSignInPage() {
        Task { @MainActor in
            signInPageReloadToken = .init()
        }
    }

    @MainActor
    func showSignInWindow(reloadHostingView: Bool = true) {
        if let window = epicSignInWindow {
            if reloadHostingView {
                window.contentView = NSHostingView(rootView: EpicWebAuthView(viewModel: self))
            }
            window.makeKeyAndOrderFront(nil)
            isEpicSignInWindowVisible = window.isVisible
            return
        }

        guard !Legendary.isSignedIn else {
            Logger.app.warning("User is already signed in, skipping sign-in window")
            return
        }

        epicSignInWindow = NSWindow(
            contentRect: .init(x: 0, y: 0, width: 750, height: 500),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )

        epicSignInWindow?.identifier = .init("epic-signin")
        epicSignInWindow?.contentView = NSHostingView(rootView: EpicWebAuthView(viewModel: self))
        epicSignInWindow?.titlebarAndTextHidden = true
        epicSignInWindow?.center()
        epicSignInWindow?.makeKeyAndOrderFront(nil)
        epicSignInWindow?.isReleasedWhenClosed = false
        epicSignInWindow?.delegate = self
        isEpicSignInWindowVisible = epicSignInWindow?.isVisible ?? false

        NSApp.activate(ignoringOtherApps: true)
    }

    @MainActor
    func invokeSignInError(
        errorMessage: String = Legendary.SignInError().localizedDescription,
        errorDescription: String
    ) {
        guard let window = epicSignInWindow, window.isVisible else {
            Logger.app.warning("Sign-in window isn't visible, skipping error alert")
            return
        }

        let error = NSAlert()
        error.messageText = errorMessage
        error.informativeText = errorDescription
        error.addButton(withTitle: String(localized: "Close"))

        error.beginSheetModal(for: window) { response in
            if case .alertFirstButtonReturn = response {
                self.closeSignInWindow()
            }
        }
    }

    @MainActor
    func closeSignInWindow() {
        epicSignInWindow?.orderOut(nil)
        isEpicSignInWindowVisible = false
        epicSignInWindow = nil
    }

    func windowWillClose(_ notification: Notification) {
        closeSignInWindow()
    }
}

// MARK: - Interceptor web view

private struct EpicInterceptorWebView: NSViewRepresentable {
    @ObservedObject var viewModel: EpicWebAuthViewModel
    @Binding var isWebAuthViewBlurred: Bool
    @CodableAppStorage("epicGamesWebDataStore") var epicGamesWebDataStore: UUID = .init()

    let completion: (String) -> Void

    class Coordinator: NSObject, WKNavigationDelegate {
        let parent: EpicInterceptorWebView

        /// The reload token this web view has already acted upon.
        var handledReloadToken: UUID?

        /// Guards against submitting the same code twice, e.g. if `didFinish` fires more than once
        /// for the same page. Epic only honours an authorization code once.
        private var submittedCodes: Set<String> = .init()

        /// Called when a fresh sign-in page is requested, so that a code served again after a
        /// reload is still offered rather than silently discarded.
        func forgetSubmittedCodes() {
            submittedCodes.removeAll()
        }

        init(parent: EpicInterceptorWebView) {
            self.parent = parent
        }

        /// Whether a page is the endpoint that hands back an authorization code,
        /// and so is expected to contain one.
        private func isAuthorizationRedirect(_ url: URL?) -> Bool {
            guard let path = url?.path else { return false }
            return path.contains("/id/api/redirect") || path.contains("/launcher/authorized")
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            presentError(
                message: String(localized: "Error accessing the Epic Games webpage."),
                description: error.localizedDescription
            )
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            let url = webView.url

            webView.evaluateJavaScript("document.body.innerText") { result, error in
                guard error == nil else {
                    self.presentError(
                        message: String(localized: "Error accessing the Epic Games webpage."),
                        description: error?.localizedDescription ?? String(localized: "Unknown Error.")
                    )
                    return
                }

                let content = (result as? String) ?? .init()
                let json: JSON? = content.data(using: .utf8).flatMap { try? JSON(data: $0) }

                // Epic reports a refused sign-in as a JSON error body
                if let json, let errorCode = json["errorCode"].string, var errorDescription = json["message"].string {
                    if errorCode == "errors.com.epicgames.oauth.corrective_action_required" {
                        errorDescription = String(localized: """
                            Please visit https://www.epicgames.com/id/login/correction on a normal web browser,
                            and then try signing in through Mythic again.
                            """)
                    }

                    self.presentError(
                        message: Legendary.SignInError().localizedDescription,
                        description: errorDescription
                    )
                    return
                }

                // the authorization code, as carried by the page body or by the URL itself.
                // Epic has changed the payload's shape before, so accept any of its known forms —
                // but only scan loosely once we know we're on the page that is meant to carry a code.
                let code: String? = {
                    for key in ["authorizationCode", "code"] where !(json?[key].stringValue ?? .init()).isEmpty {
                        return json?[key].stringValue
                    }

                    guard self.isAuthorizationRedirect(url) else { return nil }

                    return Legendary.extractAuthorizationCode(from: url?.absoluteString ?? .init())
                        ?? Legendary.extractAuthorizationCode(from: content)
                }()

                guard let code else {
                    // every other page in the flow (the login form, SSO hand-offs, …) legitimately
                    // has no code; only complain once we're on the page that should have had one.
                    guard self.isAuthorizationRedirect(url) else { return }

                    self.presentError(
                        message: Legendary.SignInError().localizedDescription,
                        description: String(localized: """
                            The signin page did not return an authorization code.
                            Please attempt to sign in using your main web browser (e.g. Safari), Check your network settings, and try again.
                            """)
                    )
                    return
                }

                guard self.submittedCodes.insert(code).inserted else {
                    Logger.app.debug("Ignoring an authorization code Mythic has already submitted.")
                    return
                }

                self.parent.completion(code)
            }
        }

        private func presentError(message: String, description: String) {
            parent.isWebAuthViewBlurred = true // no animation

            parent.viewModel.invokeSignInError(errorMessage: message, errorDescription: description)

            withAnimation { parent.isWebAuthViewBlurred = false }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()

        config.websiteDataStore = WKWebsiteDataStore(forIdentifier: epicGamesWebDataStore)

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        context.coordinator.handledReloadToken = viewModel.signInPageReloadToken
        webView.load(URLRequest(url: EpicWebAuthView.signInURL))
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {
        let token = viewModel.signInPageReloadToken
        guard context.coordinator.handledReloadToken != token else { return }
        context.coordinator.handledReloadToken = token
        context.coordinator.forgetSubmittedCodes()

        // bypass the cache, so that Epic mints a new authorization code rather than
        // re-serving the spent one
        nsView.load(URLRequest(url: EpicWebAuthView.signInURL,
                               cachePolicy: .reloadIgnoringLocalAndRemoteCacheData))
    }

    static func dismantleNSView(_ nsView: WKWebView, coordinator: Coordinator) {
        nsView.stopLoading()
        nsView.navigationDelegate = nil
        nsView.uiDelegate = nil
    }
}
