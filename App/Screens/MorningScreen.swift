import RedcarModel
import SwiftUI

struct MorningScreen: View {
    var body: some View {
        HostScope { MorningPages(host: $0) }
            .navigationTitle("Morning")
    }
}

private struct MorningPages: View {
    let host: HostModel
    /// An earlier day being read. Nil shows the newest.
    @State private var chosen: MorningSummary.ID?
    @State private var isAsking = false
    @State private var copies = 0
    @State private var justCopied = false

    /// Newest first, whatever order they arrived in.
    private var summaries: [MorningSummary] { host.state.summaries.sorted { $0.date > $1.date } }
    private var shown: MorningSummary? { summaries.first { $0.id == chosen } ?? summaries.first }
    private var isWriting: Bool { isAsking || summaries.contains { $0.state == .writing } }

    var body: some View {
        Group {
            if let shown { page(shown) } else { empty }
        }
        .toolbar {
            // Keeps these apart from the window's own New Agent button.
            ToolbarSpacer(.fixed, placement: .primaryAction)
            ToolbarItemGroup(placement: .primaryAction) {
                if let shown, shown.state == .ready, !shown.isEmpty {
                    Button(justCopied ? "Copied" : "Copy for Standup", systemImage: justCopied ? "checkmark" : "doc.on.doc") {
                        Pasteboard.copy(shown.standupText())
                        copies += 1
                    }
                    .contentTransition(.symbolEffect(.replace))
                    .help("Copy yesterday, today and blockers as text")
                }
                if shown != nil {
                    Button("Write Now", systemImage: "arrow.clockwise", action: write)
                        .disabled(isWriting)
                        .help("Write a fresh summary now")
                }
            }
        }
        .task(id: copies) {
            guard copies > 0 else { return }
            justCopied = true
            try? await Task.sleep(for: .seconds(2))
            justCopied = false
        }
    }

    private func page(_ summary: MorningSummary) -> some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: 36) {
                    if summary.id != summaries.first?.id {
                        Button("Back to the newest", systemImage: "chevron.backward") { chosen = nil }
                            .buttonStyle(.borderless)
                    } else if !Calendar.current.isDateInToday(summary.date) {
                        notToday
                    }
                    SummaryPage(host: host, summary: summary)
                    Divider()
                    SummarySchedule(host: host)
                    earlier(than: summary)
                }
                .lineSpacing(3)
                .frame(maxWidth: 620)
                .scenePadding(.horizontal)
                .padding(.vertical, 32)
                .frame(maxWidth: .infinity)
                .id("top")
            }
            .background { Color.cream.opacity(0.45).ignoresSafeArea() }
            .onChange(of: summary.id) { reader.scrollTo("top", anchor: .top) }
        }
    }

    private var notToday: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Today’s summary isn’t written yet. This is the last one.").foregroundStyle(.secondary)
            Button("Write Today’s Now", action: write).disabled(isWriting)
        }
    }

    @ViewBuilder private func earlier(than shown: MorningSummary) -> some View {
        let others = summaries.filter { $0.id != shown.id }
        if !others.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                Text(shown.id == summaries.first?.id ? "Earlier" : "Other days")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                ForEach(others) { summary in
                    Button { chosen = summary.id } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(day(summary)).font(.callout).foregroundStyle(.secondary)
                            Text(line(summary))
                        }
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    /// The day, with the time when there is more than one that day.
    private func day(_ summary: MorningSummary) -> String {
        let day = summary.date.formatted(.dateTime.weekday(.wide).month(.wide).day())
        let isOnly = summaries.filter { Calendar.current.isDate($0.date, inSameDayAs: summary.date) }.count == 1
        return isOnly ? day : "\(day), \(summary.date.formatted(date: .omitted, time: .shortened))"
    }

    private func line(_ summary: MorningSummary) -> String {
        switch summary.state {
        case .writing: "Being written"
        case .failed: "Couldn’t be written"
        case .ready: summary.headline.withoutPadding.isEmpty ? "No headline" : summary.headline
        }
    }

    private var empty: some View {
        ScrollView {
            VStack(spacing: 24) {
                ContentUnavailableView {
                    VStack(spacing: 10) {
                        Image(systemName: "sun.horizon").font(.largeTitle).foregroundStyle(.secondary)
                        Text("Ready before standup").font(.system(.title, design: .serif)).foregroundStyle(.primary)
                    }
                } description: {
                    Text("Each morning, Redcar writes one page about what you did, what is next, and what needs you.")
                    if let trouble = host.trouble(with: .claude) { Text("First, Claude Code needs setting up. \(trouble)") }
                } actions: {
                    Button(isWriting ? "Writing…" : "Write One Now", action: write)
                        .buttonStyle(.borderedProminent)
                        .tint(.carRed)
                        .disabled(isWriting || host.trouble(with: .claude) != nil)
                }
                SummarySchedule(host: host)
            }
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .background { Color.cream.opacity(0.45).ignoresSafeArea() }
    }

    private func write() {
        isAsking = true
        chosen = nil
        Task {
            await host.attempt(.writeSummaryNow)
            isAsking = false
        }
    }
}
