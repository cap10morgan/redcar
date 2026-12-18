import RedcarCore
import SwiftUI

/// The Sessions screen: every Claude Code run a trigger started, plus events waiting for approval.
struct SessionsView: View {
    @Environment(RedcarEngine.self) private var engine
    @State private var selectedID: ClaudeRun.ID?

    var body: some View {
        let runs = engine.runner.runs.filter { $0.status != .dismissed }
        Group {
            if runs.isEmpty {
                ContentUnavailableView(
                    "No sessions yet",
                    systemImage: "play.circle",
                    description: Text("When a trigger fires, the Claude Code session it starts will show up here.")
                )
            } else {
                HSplitView {
                    List(runs, selection: $selectedID) { run in
                        RunRow(run: run).tag(run.id)
                    }
                    .frame(minWidth: 240, idealWidth: 280)
                    Group {
                        if let run = runs.first(where: { $0.id == selectedID }) {
                            RunDetail(run: run)
                        } else {
                            ContentUnavailableView("Select a session", systemImage: "play.circle")
                        }
                    }
                    .frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .navigationTitle("Sessions")
        .toolbar {
            Button("Clear finished", systemImage: "trash") { engine.runner.clearFinished() }
        }
    }
}

private struct RunRow: View {
    let run: ClaudeRun

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(run.event.title).lineLimit(2)
                Text("\(run.pluginName) · \(run.createdAt.formatted(date: .omitted, time: .shortened))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } icon: {
            StatusIcon(status: run.status)
        }
    }
}

private struct StatusIcon: View {
    let status: ClaudeRun.Status

    var body: some View {
        switch status {
        case .awaitingApproval: Image(systemName: "hand.raised").foregroundStyle(.orange)
        case .queued: Image(systemName: "clock").foregroundStyle(.secondary)
        case .running: ProgressView().controlSize(.small)
        case .succeeded: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed: Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
        case .cancelled, .dismissed: Image(systemName: "minus.circle").foregroundStyle(.secondary)
        }
    }
}

private struct RunDetail: View {
    @Environment(RedcarEngine.self) private var engine
    let run: ClaudeRun

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding()
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(run.entries) { entry in
                            EntryView(entry: entry).id(entry.id)
                        }
                    }
                    .padding()
                    .textSelection(.enabled)
                }
                .onChange(of: run.entries.count) {
                    if let last = run.entries.last { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(run.event.title).font(.headline)
                Spacer()
                if let url = run.event.url.flatMap(URL.init(string:)) {
                    Link("Open", destination: url)
                }
            }
            Text(run.workingDirectory).font(.caption).foregroundStyle(.secondary)
            DisclosureGroup("Prompt") {
                Text(run.prompt)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                switch run.status {
                case .awaitingApproval:
                    Button("Run Claude Code") { engine.runner.approve(run) }.keyboardShortcut(.defaultAction)
                    Button("Dismiss") { engine.runner.dismiss(run) }
                case .queued, .running:
                    Button("Stop") { engine.runner.cancel(run) }
                default:
                    EmptyView()
                }
                Spacer()
                if let cost = run.costUSD {
                    Text(cost, format: .currency(code: "USD")).font(.caption).foregroundStyle(.secondary)
                }
                if let resume = run.resumeCommand {
                    Button("Copy resume command") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(resume, forType: .string)
                    }
                    .help("Paste into Terminal to continue this conversation in Claude Code")
                }
            }
        }
    }
}

private struct EntryView: View {
    let entry: RunEntry

    var body: some View {
        switch entry.kind {
        case .user:
            Text(entry.text).bold()
        case .text:
            Text(entry.text)
        case .toolUse(let name):
            Label {
                Text(entry.text).font(.system(.callout, design: .monospaced)).lineLimit(4)
            } icon: {
                Text(name).font(.caption.bold()).padding(.horizontal, 4)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
            }
        case .toolResult(let isError):
            Text(entry.text)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(isError ? Color.red : Color.secondary)
                .lineLimit(6)
                .padding(.leading, 12)
        case .note:
            Text(entry.text).font(.caption).foregroundStyle(.secondary)
        case .error:
            Label(entry.text, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
        case .result(let isError):
            VStack(alignment: .leading, spacing: 4) {
                Divider()
                Text(isError ? "Failed" : "Result").font(.caption.bold()).foregroundStyle(isError ? .red : .secondary)
                Text(entry.text)
            }
        }
    }
}
