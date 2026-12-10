//
//  RuntimeLogView.swift
//  Mythic
//

// Copyright © 2023-2025 vapidinfinity

import SwiftUI
import UniformTypeIdentifiers

/// Shows what a game's process is writing, live, so a failure to start can be read rather
/// than guessed at.
struct RuntimeLogView: View {
    private var store: RuntimeLogStore = .shared

    @State private var selectedSessionID: RuntimeLogStore.Session.ID?
    @State private var searchText: String = ""
    @State private var isFollowing: Bool = true
    @State private var isExporterPresented: Bool = false

    private var selectedSession: RuntimeLogStore.Session? {
        store.sessions.first(where: { $0.id == selectedSessionID }) ?? store.sessions.first
    }

    var body: some View {
        NavigationSplitView {
            List(store.sessions, selection: $selectedSessionID) { session in
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.gameTitle)
                        .font(.headline)
                        .lineLimit(1)

                    Text(session.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    Text(session.startedAt, style: .time)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                .tag(session.id)
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 220)
            .overlay {
                if store.sessions.isEmpty {
                    ContentUnavailableView(
                        "No sessions yet",
                        systemImage: "text.alignleft",
                        description: Text("Run or install a game and its output appears here.")
                    )
                }
            }
        } detail: {
            if let selectedSession {
                LogContentView(
                    log: selectedSession.log,
                    searchText: searchText,
                    isFollowing: isFollowing
                )
                .navigationTitle(selectedSession.gameTitle)
                .navigationSubtitle(selectedSession.subtitle)
                .toolbar {
                    ToolbarItemGroup {
                        Toggle(isOn: $isFollowing) {
                            Label("Follow", systemImage: "arrow.down.to.line")
                        }
                        .help("Keep scrolling to the newest output")

                        Button("Copy", systemImage: "doc.on.doc") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(selectedSession.log.text, forType: .string)
                        }
                        .help("Copy the whole log")

                        Button("Save…", systemImage: "square.and.arrow.down") {
                            isExporterPresented = true
                        }
                        .help("Save the log to a file")
                    }
                }
                .fileExporter(
                    isPresented: $isExporterPresented,
                    document: TextDocument(text: selectedSession.log.text),
                    contentType: .plainText,
                    defaultFilename: "\(selectedSession.gameTitle).log"
                ) { _ in }
            } else {
                ContentUnavailableView(
                    "No session selected",
                    systemImage: "text.alignleft"
                )
            }
        }
        .searchable(text: $searchText, prompt: "Filter output")
        .frame(minWidth: 700, minHeight: 420)
    }
}

extension RuntimeLogView {
    /// Lazily rendered, because a session can hold thousands of lines and rendering them
    /// all eagerly makes the window hitch while a game is running.
    struct LogContentView: View {
        let log: GameOperation.OutputLog
        let searchText: String
        let isFollowing: Bool

        private var lines: [GameOperation.OutputLog.Line] {
            guard !searchText.isEmpty else { return log.lines }
            return log.lines.filter { $0.text.localizedCaseInsensitiveContains(searchText) }
        }

        var body: some View {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(lines) { line in
                            Text(line.text)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(Self.style(for: line.text))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id(line.id)
                        }
                    }
                    .padding(.horizontal)
                    .padding(.vertical, 8)
                }
                .overlay {
                    if lines.isEmpty {
                        ContentUnavailableView(
                            searchText.isEmpty ? "No output yet" : "No matching lines",
                            systemImage: searchText.isEmpty ? "clock" : "magnifyingglass"
                        )
                    }
                }
                .onChange(of: lines.last?.id) { _, newValue in
                    guard isFollowing, let newValue else { return }
                    withAnimation(.easeOut(duration: 0.1)) {
                        proxy.scrollTo(newValue, anchor: .bottom)
                    }
                }
            }
        }

        /// wine and legendary both mark their own severity in the line itself, so colour it
        /// rather than making the reader scan for it.
        private static func style(for line: String) -> HierarchicalShapeStyle {
            if line.contains("err:") || line.contains("ERROR:") || line.contains("CRITICAL:") {
                return .primary
            } else if line.contains("fixme:") || line.contains("warn:") || line.contains("WARNING:") {
                return .secondary
            }

            return .secondary
        }
    }

    /// Minimal `FileDocument` so the log can be written out with the standard save panel.
    struct TextDocument: FileDocument {
        static var readableContentTypes: [UTType] { [.plainText] }

        var text: String

        init(text: String) {
            self.text = text
        }

        init(configuration: ReadConfiguration) throws {
            guard let data = configuration.file.regularFileContents else {
                throw CocoaError(.fileReadCorruptFile)
            }
            self.text = String(decoding: data, as: UTF8.self)
        }

        func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
            .init(regularFileWithContents: Data(text.utf8))
        }
    }
}

#Preview {
    RuntimeLogView()
}
