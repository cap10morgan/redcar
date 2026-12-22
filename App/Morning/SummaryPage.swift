import RedcarModel
import SwiftUI

/// One morning's summary, set as a page to read.
struct SummaryPage: View {
    let host: HostModel
    let summary: MorningSummary

    @Environment(AppModel.self) private var model
    @ScaledMetric(relativeTo: .largeTitle) private var headlineSize = 30

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            VStack(alignment: .leading, spacing: 10) {
                Text(summary.date, format: .dateTime.weekday(.wide).month(.wide).day())
                    .foregroundStyle(.secondary)
                if summary.state == .ready {
                    Text(headline)
                        .font(.system(size: headlineSize, weight: .medium, design: .serif))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                }
            }
            switch summary.state {
            case .writing:
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Reading your agents, GitHub and Jira, then writing. This can take a minute.")
                        .foregroundStyle(.secondary)
                }
            case .failed(let reason):
                VStack(alignment: .leading, spacing: 12) {
                    Label("This summary couldn’t be written", systemImage: "exclamationmark.triangle")
                        .symbolRenderingMode(.multicolor)
                        .font(.headline)
                    Text(reason)
                    Button("Try Again") { host.run(.writeSummaryNow) }
                }
            case .ready:
                section("Needs you", summary.needsYou, isForUser: true)
                section(summary.pastTitle(), summary.yesterday)
                section(summary.todayTitle(), summary.today)
                section("Blockers", summary.blockers)
                gaps
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var headline: String {
        if !summary.headline.trimmed.isEmpty { return summary.headline }
        return summary.isEmpty ? "Nothing to report." : "Here is where things stand."
    }

    @ViewBuilder private func section(_ title: String, _ lines: [MorningSummary.Line], isForUser: Bool = false) -> some View {
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Group {
                    if isForUser {
                        Label(title, systemImage: Agent.State.waiting.symbol).foregroundStyle(Color.brass)
                    } else {
                        Text(title)
                    }
                }
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in row(line) }
            }
        }
    }

    private func row(_ line: MorningSummary.Line) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                text(line).fixedSize()
                Spacer(minLength: 0)
                agentLink(line)
            }
            VStack(alignment: .leading, spacing: 6) {
                text(line)
                agentLink(line)
            }
        }
    }

    @ViewBuilder private func text(_ line: MorningSummary.Line) -> some View {
        if let url = line.url {
            Link(destination: url) {
                // The arrow is part of the text so that it wraps with the last word.
                Text("\(line.text) \(Text(Image(systemName: "arrow.up.right")).font(.footnote).foregroundStyle(.secondary))")
                    .multilineTextAlignment(.leading)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(line.text)
            .accessibilityHint("Opens in your browser")
            .help(url.absoluteString)
        } else {
            Text(line.text)
        }
    }

    @ViewBuilder private func agentLink(_ line: MorningSummary.Line) -> some View {
        if let agent = line.agentID.flatMap(host.agent) {
            Button { model.open(agent.id, on: host.id) } label: {
                Label(agent.state.title, systemImage: agent.state.symbol)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(agent.state.color)
            .fixedSize()
            .accessibilityLabel("Open agent \(agent.title), \(agent.state.title)")
            .help("Open “\(agent.title)”")
        }
    }

    @ViewBuilder private var gaps: some View {
        if !summary.gaps.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Couldn’t be read").font(.headline)
                ForEach(summary.gaps, id: \.self) { Text($0) }
            }
            .foregroundStyle(.secondary)
        }
    }
}
