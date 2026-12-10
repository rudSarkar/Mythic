//
//  RuntimeLogStore.swift
//  Mythic
//

// Copyright © 2023-2025 vapidinfinity

import Foundation
import Observation

/// Keeps the runtime output of recent game sessions so it can be read while a game runs,
/// and after it exits.
///
/// Every Windows game runs inside a container, through legendary or wine, and when one of
/// those fails the explanation is in what the process wrote. Previously that output went to
/// the unified log at `debug` level, which macOS keeps in memory and discards, so by the
/// time anyone looked for it there was nothing left. Sessions are held here instead.
@Observable @MainActor final class RuntimeLogStore {
    static let shared: RuntimeLogStore = .init()

    struct Session: Identifiable {
        let id: UUID = .init()
        let gameTitle: String
        /// The container the process runs in, when there is one. macOS-native games have none.
        let containerName: String?
        let operation: GameOperation.ActiveOperationType
        let startedAt: Date
        let log: GameOperation.OutputLog

        var subtitle: String {
            [operation.description, containerName]
                .compactMap { $0 }
                .joined(separator: " · ")
        }
    }

    /// Newest first.
    private(set) var sessions: [Session] = .init()

    private let retainedSessionCount: Int = 15

    private init() { }

    /// Opens a session and returns the log its process should write into.
    ///
    /// Takes plain values rather than the `Game` itself: `Game` is a non-Sendable reference
    /// type, and launches are started from outside the main actor.
    func beginSession(
        gameTitle: String,
        containerName: String?,
        operation: GameOperation.ActiveOperationType
    ) -> GameOperation.OutputLog {
        let log: GameOperation.OutputLog = .init()

        sessions.insert(
            .init(
                gameTitle: gameTitle,
                containerName: containerName,
                operation: operation,
                startedAt: .now,
                log: log
            ),
            at: 0
        )

        if sessions.count > retainedSessionCount {
            sessions.removeLast(sessions.count - retainedSessionCount)
        }

        return log
    }

    func removeAllSessions() {
        sessions.removeAll()
    }
}
