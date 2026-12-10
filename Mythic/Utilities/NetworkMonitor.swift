//
//  NetworkMonitor.swift
//  Mythic
//
//  Created by vapidinfinity (esi) on 8/2/2024.
//

// Reference: https://arc.net/l/quote/ivjknjyv

// Copyright © 2023-2025 vapidinfinity

import Foundation
import Network
import SwiftUI
import OSLog

final class NetworkMonitor: ObservableObject, @unchecked Sendable {
    static let shared: NetworkMonitor = .init()

    private let monitor: NWPathMonitor = .init()
    private let queue: DispatchQueue = .init(label: "NetworkMonitor", qos: .background)

    @MainActor @Published private(set) var isConnected: Bool = false

    @MainActor @Published private(set) var epicAccessibilityState: NetworkAccessibility?
    enum NetworkAccessibility {
        case accessible
        case checking
        case inaccessible
    }

     private init() {
         monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }

            Task { @MainActor in
                self.isConnected = (path.status == .satisfied)

                if self.isConnected {
                    await self.checkEpicAccessibility()
                } else {
                    self.epicAccessibilityState = .inaccessible
                }
            }
        }

         monitor.start(queue: queue)
    }

    /// Re-evaluates whether Epic Games is reachable.
    ///
    /// Worth calling before anything that needs Epic to be up, since the state is otherwise only
    /// refreshed when the network path changes — which may be a long time, or never.
    @discardableResult
    func refreshEpicAccessibility() async -> NetworkAccessibility {
        await checkEpicAccessibility()
        return await MainActor.run { self.epicAccessibilityState ?? .inaccessible }
    }

    private func checkEpicAccessibility() async {
        await MainActor.run {
            self.epicAccessibilityState = .checking
        }

        // deliberately the service legendary authenticates and fetches entitlements against,
        // rather than the storefront website: that is what being "accessible" has to mean here.
        let request = URLRequest(
            url: .init(string: "https://account-public-service-prod.ol.epicgames.com/account/api/oauth/token")!,
            cachePolicy: .reloadIgnoringLocalAndRemoteCacheData,
            timeoutInterval: .init(5)
        )

        // any HTTP response means we reached Epic; this is a reachability check, not a health check.
        // the endpoint rejects an unauthenticated GET, and that rejection is itself the proof.
        let state: NetworkAccessibility
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            state = (response as? HTTPURLResponse) != nil ? .accessible : .inaccessible
        } catch {
            Logger.app.warning("Epic Games appears unreachable: \(error.localizedDescription)")
            state = .inaccessible
        }

        // never leave the state stuck at '.checking': everything Epic-related is gated on it
        await MainActor.run {
            self.epicAccessibilityState = state
        }
    }
}

#Preview {
    ContentView()
        .environmentObject(NetworkMonitor.shared)
}
