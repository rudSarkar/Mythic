//
//  GameOperation.swift
//  Mythic
//
//  Created by vapidinfinity (esi) on 17/11/2025.
//

// Copyright © 2023-2025 vapidinfinity

import Foundation
import OSLog
import AppKit

@Observable final class GameOperation: Operation, Identifiable, @unchecked Sendable {
    private let log: Logger = .custom(category: "GameOperation")

    let id: UUID = .init()
    let game: Game
    let type: ActiveOperationType
    private let _progress: Progress
    private(set) var progressKVOBridge: ProgressKVOBridge

    /// The underlying code that is run when the operation's conditions to run are met.
    /// - Parameter #1: the mutable `Progress` instance, which should be updated as the operation's function progresses in — well — progress.
    /// - Note: This function is called within a `Task`, which is cancellable by the user.
    /// - Note: To best handle task cancellation, use `withTaskCancellationHandler` within the closure.
    let function: (Progress) async throws -> Void

    var error: Error?
    
    private var task: Task<Void, Never>?

    /// Everything the operation's underlying process wrote, kept so that a failure can be
    /// shown to the user instead of being logged at `debug` level and then discarded.
    let outputLog: OutputLog

    init(game: Game,
         type: ActiveOperationType,
         progress: Progress = .init(),
         outputLog: OutputLog = .init(),
         function: @escaping (Progress) async throws -> Void) {
        self.game = game
        self.type = type
        self._progress = progress
        self.progressKVOBridge = .init(progress: progress)
        self.outputLog = outputLog
        self.function = function

        // initialise `Operation`
        super.init()
    }
    
    // MARK: `Operation` inheritance overrides
    override func start() {
        guard !isCancelled else {
            log.notice("Operation \(self.debugDescription) has been cancelled before commencing.")
            isFinished = true; return
        }
        
        task = Task(priority: .utility) {
            defer {
                isExecuting = false
                isFinished = true
            }
            
            do {
                isExecuting = true
                try Task.checkCancellation()
                try await function(_progress)
            } catch is CancellationError {
                log.notice("Operation \(self.debugDescription) was cancelled.")
            } catch {
                self.error = error
                log.error("Error occurred in operation \(self.debugDescription): \(error.localizedDescription).")
            }
        }
    }
    
    override func cancel() {
        task?.cancel()
        super.cancel()
    }
    
    override var isAsynchronous: Bool { true }

    private var _isExecuting = false
    override private(set) var isExecuting: Bool {
        get { _isExecuting }
        set { // + KVO awareness, to spec
            willChangeValue(for: \.isExecuting)
            _isExecuting = newValue
            didChangeValue(for: \.isExecuting)
        }
    }

    private var _isFinished = false
    override private(set) var isFinished: Bool {
        get { _isFinished }
        set { // + KVO awareness, to spec
            willChangeValue(for: \.isFinished)
            _isFinished = newValue
            didChangeValue(for: \.isFinished)
        }
    }
}

extension GameOperation {
    override var description: String { "\(type) \(game)" }
    override var debugDescription: String { "[\(id)] \(type) for game \(game.debugDescription)" }
}

// MARK: - OutputLog

extension GameOperation {
    /// A live, capped record of a process' output, observable while the process runs.
    ///
    /// Lines arrive on whichever thread the pipe's readability handler runs on, so they are
    /// buffered under a lock and flushed to `lines` on the main actor. The flush is
    /// coalesced because wine can emit hundreds of lines a second, and driving a SwiftUI
    /// update per line would spend the entire frame budget on the log view.
    ///
    /// Only the tail is retained: a long session emits megabytes, and the cause of a
    /// failure is at the end.
    @Observable final class OutputLog: @unchecked Sendable {
        struct Line: Identifiable, Sendable, Hashable {
            let id: Int
            let text: String
        }

        private let lock: NSLock = .init()
        private var pending: [String] = .init()
        private var nextID: Int = 0
        private var isFlushScheduled: Bool = false
        private let retainedLineCount: Int

        /// - Important: main actor only; the background side writes through `append(_:)`.
        private(set) var lines: [Line] = .init()

        init(retainedLineCount: Int = 5000) {
            self.retainedLineCount = retainedLineCount
        }

        @MainActor var isEmpty: Bool { lines.isEmpty && lock.withLock { pending.isEmpty } }

        @MainActor var text: String { lines.map(\.text).joined(separator: "\n") }

        func append(_ line: String) {
            let shouldScheduleFlush: Bool = lock.withLock {
                pending.append(line)

                guard !isFlushScheduled else { return false }
                isFlushScheduled = true
                return true
            }

            guard shouldScheduleFlush else { return }

            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(120))
                self?.flush()
            }
        }

        @MainActor
        func flush() {
            let incoming: [Line] = lock.withLock {
                isFlushScheduled = false

                defer { pending.removeAll(keepingCapacity: true) }

                return pending.map { text in
                    defer { nextID += 1 }
                    return Line(id: nextID, text: text)
                }
            }

            guard !incoming.isEmpty else { return }

            lines.append(contentsOf: incoming)

            if lines.count > retainedLineCount {
                lines.removeFirst(lines.count - retainedLineCount)
            }
        }
    }

    /// Writes the captured output to a file the user can open, read and attach to a report.
    ///
    /// `~/Library/Logs` is the conventional location for this, and Console.app lists it
    /// under Log Reports, so the file is reachable without knowing the path.
    /// - Returns: the written file's location.
    @MainActor
    func writeOutputLog() throws -> URL {
        outputLog.flush()

        let directory: URL = try FileManager.default.url(
            for: .libraryDirectory, in: .userDomainMask, appropriateFor: nil, create: false
        )
        .appending(path: "Logs/Mythic", directoryHint: .isDirectory)

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let safeTitle: String = game.title
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: "-")

        let timestamp: String = {
            let formatter: DateFormatter = .init()
            formatter.dateFormat = "yyyy-MM-dd-HHmmss"
            return formatter.string(from: .now)
        }()

        let location: URL = directory
            .appending(path: "\(safeTitle.isEmpty ? "game" : safeTitle)-\(timestamp).log")

        let version: String = Bundle.main
            .object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"

        var contents: String = "Mythic \(version)\n"
        contents += "Operation: \(description)\n"
        contents += "Date: \(Date.now.formatted(date: .abbreviated, time: .standard))\n"

        if let error {
            contents += "Error: \(error.localizedDescription)\n"
            if let suggestion = (error as? LocalizedError)?.recoverySuggestion {
                contents += "Suggestion: \(suggestion)\n"
            }
        }

        contents += "\n--- process output ---\n"
        contents += outputLog.text
        contents += "\n"

        try contents.write(to: location, atomically: true, encoding: .utf8)
        return location
    }

    /// The directory `writeOutputLog()` writes to.
    static var logDirectory: URL? {
        try? FileManager.default.url(
            for: .libraryDirectory, in: .userDomainMask, appropriateFor: nil, create: false
        )
        .appending(path: "Logs/Mythic", directoryHint: .isDirectory)
    }

    /// Deletes all but the most recent logs, so that recording every launch does not
    /// accumulate indefinitely.
    static func pruneOutputLogs(keeping keptCount: Int = 20) {
        guard let logDirectory else { return }

        let logs: [URL] = (try? FileManager.default.contentsOfDirectory(
            at: logDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey]
        )) ?? []

        let sorted: [URL] = logs
            .filter { $0.pathExtension == "log" }
            .sorted {
                let first = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let second = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return first > second
            }

        for log in sorted.dropFirst(keptCount) {
            try? FileManager.default.removeItem(at: log)
        }
    }

    /// Opens the log directory in Finder, creating it first so the menu item is never a no-op
    /// on a machine where nothing has failed yet.
    static func revealLogDirectory() {
        guard let logDirectory else { return }

        do {
            try FileManager.default.createDirectory(at: logDirectory, withIntermediateDirectories: true)
            NSWorkspace.shared.open(logDirectory)
        } catch {
            Logger.app.error("Unable to open log directory: \(error.localizedDescription)")
        }
    }
}

// MARK: - Types

extension GameOperation {
    enum ActiveOperationType {
        // case download
        case install
        case repair
        case update
        case move
        case uninstall
        case launch
        
        var modifiesFiles: Bool {
            switch self {
            case .launch:  false
            default:        true
            }
        }
    }
}

extension GameOperation.ActiveOperationType: CustomStringConvertible {
    var description: String {
        switch self {
        // case .download:     String(localized: "Downloading")
        case .install:      String(localized: "Installing")
        case .repair:       String(localized: "Repairing")
        case .update:       String(localized: "Updating")
        case .move:         String(localized: "Moving")
        case .uninstall:    String(localized: "Uninstalling")
        case .launch:       String(localized: "Running")
        }
    }
}

// MARK: - ProgressKVOBridge
@Observable final class ProgressKVOBridge: @unchecked Sendable {
    // swiftlint:disable:next identifier_name
    let _progress: Progress

    // Observables that mirror `Progress`
    private(set) var fractionCompleted: Double = 0.0
    private(set) var completedUnitCount: Int64 = 0
    private(set) var totalUnitCount: Int64 = 0
    private(set) var throughput: Int?
    private(set) var estimatedTimeRemaining: TimeInterval?
    private(set) var fileTotalCount: Int?
    private(set) var fileCompletedCount: Int?

    private var observers: Set<NSKeyValueObservation>
    private var lock: NSRecursiveLock = .init()
    private var pollingTimer: Timer?

    // register KVOs and send to observables
    init(progress: Progress) {
        self._progress = progress
        self.observers = .init()

        observers.insert(self._progress.observe(\.fractionCompleted, options: [.new]) { [weak self] _, change in
            guard let self, let newValue = change.newValue else { return }
            Task { @MainActor in
                lock.withLock({ self.fractionCompleted = newValue })
            }
        })

        observers.insert(self._progress.observe(\.completedUnitCount, options: [.new]) { [weak self] _, change in
            guard let self, let newValue = change.newValue else { return }
            Task { @MainActor in
                lock.withLock({ self.completedUnitCount = newValue })
            }
        })

        observers.insert(self._progress.observe(\.totalUnitCount, options: [.new]) { [weak self] _, change in
            guard let self, let newValue = change.newValue else { return }
            Task { @MainActor in
                lock.withLock({ self.totalUnitCount = newValue })
            }
        })

        // polling task to update KVO-incompatible variables
        Task { @MainActor [weak self] in
            while let self = self {
                lock.withLock({ self.throughput = self._progress.throughput })
                lock.withLock({ self.estimatedTimeRemaining = self._progress.estimatedTimeRemaining })
                lock.withLock({ self.fileTotalCount = self._progress.fileTotalCount })
                lock.withLock({ self.fileCompletedCount = self._progress.fileCompletedCount })

                try await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    deinit { observers.forEach({ $0.invalidate() }) }
}
