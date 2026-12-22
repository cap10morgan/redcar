import Foundation
import Observation
import RedcarModel
import UserNotifications
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Where notices go. The system in the app, a list in tests.
@MainActor
protocol NoticePosting {
    func askPermission() async
    func post(_ notice: Notice)
    func withdraw(_ ids: [String])
    func setBadge(_ count: Int)
}

/// Watches every host and tells the person what changed while they were looking elsewhere.
@MainActor
final class Notifier {
    private let model: AppModel
    private let center: any NoticePosting
    private let isLooking: @MainActor () -> Bool
    private var planner = NoticePlanner()
    private var hasAsked = false
    private var watching: Task<Void, Never>?
    var showWindow: () -> Void = {}
    var openPage: @MainActor (URL) -> Void = Notifier.openInBrowser

    /// - Parameter isLooking: whether Redcar's window is in front.
    init(model: AppModel, center: any NoticePosting = SystemNotices(), isLooking: @escaping @MainActor () -> Bool = Notifier.isWindowInFront) {
        self.model = model
        self.center = center
        self.isLooking = isLooking
    }

    func start() {
        guard watching == nil else { return }
        let model = model
        watching = Task { [weak self] in
            for await hosts in Observations({ model.hosts.filter { $0.connection == .connected }.map(\.state) }) {
                guard let self else { return }
                await self.update(hosts)
            }
        }
    }

    func stop() {
        watching?.cancel()
        watching = nil
    }

    func update(_ hosts: [HostState]) async {
        center.setBadge(model.waitingCount)
        let looking = isLooking()
        let news = hosts.map { host in
            planner.update(host, hostLabel: model.hosts.count > 1 ? host.host.name : nil) { looking && isShown($0) }
        }
        // Asked once there is something to be told about, not on first launch.
        if !hasAsked, hosts.contains(where: { !$0.agents.isEmpty || !$0.summaries.isEmpty }) {
            hasAsked = true
            await center.askPermission()
            center.setBadge(model.waitingCount)
        }
        for news in news {
            if !news.settled.isEmpty { center.withdraw(news.settled) }
            news.notices.forEach(center.post)
        }
    }

    private func isShown(_ link: Notice.Link) -> Bool {
        switch link.place {
        case .agent: model.screen == .agents && model.selectedAgent?.agent == link.agent && model.selectedAgent?.host == link.host
        case .morning: model.screen == .morning
        case .triggers: false
        }
    }

    // MARK: Responses

    enum Response: Equatable, Sendable {
        case open
        case option(Int)
        case text(String)
    }

    func respond(_ response: Response, to link: Notice.Link) async {
        let reply: Reply, words: String
        switch response {
        case .open: return open(link)
        case .option(let index):
            guard let question = link.question, link.options.indices.contains(index) else { return open(link) }
            words = link.options[index]
            reply = .answers([question: [words]])
        case .text(let text):
            words = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !words.isEmpty else { return open(link) }
            reply = link.question.map { .answers([$0: [words]]) } ?? .text(words)
        }
        guard let agent = link.agent else { return open(link) }
        do {
            guard let host = await connectedHost(link.host) else { throw HostError("Redcar couldn’t reach that Mac.") }
            do { _ = try await host.perform(.reply(agent, reply, requestID: link.request)) } catch let error as UnconfirmedError {
                tell("Not known yet whether your answer arrived", "Redcar finds out as soon as \(host.state.host.name) is back.", about: agent, on: link.host)
                // The system doesn't wait that long for this to return.
                Task {
                    let problem = await host.message(to: agent).settle(Unconfirmed(draft: AgentDraft(text: words)), on: host, outcome: error.outcome)
                    if problem is UnconfirmedError {
                        tell("Nobody can tell whether your answer arrived", "It is kept with the agent’s message in Redcar.", about: agent, on: link.host)
                    } else if let problem {
                        tell("Your answer wasn’t sent", problem.localizedDescription, about: agent, on: link.host)
                    }
                }
            }
        } catch {
            tell("Your answer wasn’t sent", error.localizedDescription, about: agent, on: link.host)
        }
    }

    private func tell(_ title: String, _ body: String, about agent: Agent.ID, on host: UUID) {
        center.post(Notice(id: NoticePlanner.id(agent), title: title, body: body, link: .init(place: .agent, host: host, agent: agent), makesSound: true))
    }

    private func open(_ link: Notice.Link) {
        if let url = link.url, url.scheme?.lowercased() == "https" { return openPage(url) }
        switch link.place {
        case .agent: if let agent = link.agent { model.open(agent, on: link.host) } else { model.screen = .agents }
        case .morning: model.screen = .morning
        case .triggers: model.screen = .triggers
        }
        showWindow()
    }

    /// Answering from a notification can start the app, which then needs a moment to connect.
    private func connectedHost(_ id: UUID) async -> HostModel? {
        for _ in 0..<40 {
            if let host = model.host(id), host.connection == .connected { return host }
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return nil }
        }
        return nil
    }

    static func openInBrowser(_ url: URL) {
        #if os(macOS)
        NSWorkspace.shared.open(url)
        #else
        UIApplication.shared.open(url)
        #endif
    }

    static func isWindowInFront() -> Bool {
        #if os(macOS)
        NSApp.isActive && NSApp.mainWindow?.isVisible == true
        #else
        UIApplication.shared.applicationState == .active
        #endif
    }
}

/// Posts notices through the system's notification centre and passes answers back.
@MainActor
final class SystemNotices: NSObject, NoticePosting, UNUserNotificationCenterDelegate {
    nonisolated private static let linkKey = "link"
    private static let replyAction = "reply"
    private static let optionPrefix = "option-"

    private let center = UNUserNotificationCenter.current()
    /// Buttons are registered as categories, and each question has its own.
    private var categories: [String: UNNotificationCategory] = [:]
    var onResponse: (Notifier.Response, Notice.Link) async -> Void = { _, _ in }

    /// Must run before the app finishes launching, or the click that launched it is lost.
    func takeResponses() { center.delegate = self }

    func askPermission() async {
        _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
    }

    func post(_ notice: Notice) {
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.subtitle = notice.subtitle
        content.body = notice.body
        content.threadIdentifier = notice.id
        if notice.makesSound { content.sound = .default }
        if let link = try? JSONEncoder().encode(notice.link) { content.userInfo = [Self.linkKey: link] }
        if let category = Self.category(for: notice) {
            categories[notice.id] = category
            center.setNotificationCategories(Set(categories.values))
            content.categoryIdentifier = category.identifier
        }
        center.add(UNNotificationRequest(identifier: notice.id, content: content, trigger: nil))
    }

    /// Steering an agent takes someone who can unlock the device.
    static func category(for notice: Notice) -> UNNotificationCategory? {
        var actions: [UNNotificationAction] = notice.link.options.enumerated().map {
            UNNotificationAction(identifier: "\(optionPrefix)\($0.offset)", title: $0.element, options: .authenticationRequired)
        }
        if notice.takesReply {
            actions.append(UNTextInputNotificationAction(identifier: replyAction, title: "Reply", options: .authenticationRequired, textInputButtonTitle: "Send", textInputPlaceholder: "Your answer"))
        }
        return actions.isEmpty ? nil : UNNotificationCategory(identifier: notice.id, actions: actions, intentIdentifiers: [])
    }

    func withdraw(_ ids: [String]) {
        center.removeDeliveredNotifications(withIdentifiers: ids)
        ids.forEach { categories[$0] = nil }
    }

    func setBadge(_ count: Int) {
        #if os(macOS)
        NSApp.dockTile.badgeLabel = count > 0 ? "\(count)" : nil
        #else
        center.setBadgeCount(count)
        #endif
    }

    // MARK: UNUserNotificationCenterDelegate

    /// `Notifier` has already left out what is on screen, so the rest shows even with Redcar in front.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard let data = response.notification.request.content.userInfo[Self.linkKey] as? Data,
              let link = try? JSONDecoder().decode(Notice.Link.self, from: data) else { return }
        let action = response.actionIdentifier
        let text = (response as? UNTextInputNotificationResponse)?.userText
        guard action != UNNotificationDismissActionIdentifier else { return }
        await handle(action, text: text, link: link)
    }

    private func handle(_ action: String, text: String?, link: Notice.Link) async {
        let response: Notifier.Response = if action == Self.replyAction, let text {
            .text(text)
        } else if action.hasPrefix(Self.optionPrefix), let index = Int(action.dropFirst(Self.optionPrefix.count)) {
            .option(index)
        } else {
            .open
        }
        await onResponse(response, link)
    }
}
