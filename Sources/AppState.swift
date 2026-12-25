import Foundation
import SwiftUI

// Owns every service plus the connect/disconnect logic. This used to live in ContentView,
// which worked while a single view drove the whole UI. It is also what lets the bootstrap
// run at launch instead of waiting for a view to appear.
@Observable
@MainActor
final class AppState {
    let pm = ProcessManager()
    let loc = LocationService()
    let net = NetworkMonitor()
    let setup = SetupService()
    let subs = SubscriptionService()
    let ping = PingService()
    let updater = Updater()

    var connectedAt: Date?
    private var tunnelWasUp = false

    // Servers load synchronously in SubscriptionService.init, so the Servers page appears with a
    // stale set. Pinging it would measure ids that the launch's refresh is about to replace.
    private(set) var isBootstrapped = false

    // Observable, unlike the @AppStorage-mirrored keys below: two columns show the selection and
    // only one writes it, and a reader had to carry a phantom @AppStorage for a key it never
    // edited just to be invalidated. Persisted on write.
    var selectedServerID: String {
        didSet { defaults.set(selectedServerID, forKey: "selectedServerID") }
    }

    private var locationTimer: Timer?
    private var locationTask: Task<Void, Never>?
    private let defaults = UserDefaults.standard
    // The app's own quit, which goes through applicationShouldTerminate; AppKit stays with the
    // delegate.
    private let quit: () -> Void

    init(quit: @escaping () -> Void) {
        self.quit = quit
        selectedServerID = defaults.string(forKey: "selectedServerID") ?? ""
        lastAutoServerID = defaults.string(forKey: "lastAutoServerID")
        observeTunnel()
    }

    // MARK: - Settings
    //
    // bypassDomains and bypassApps read UserDefaults directly, which @Observable does not track.
    // That is only safe because RoutingView both edits the keys and holds the matching @AppStorage,
    // so it re-renders itself and reads AppState fresh. Keep that @AppStorage where the editing is.

    var selectedServer: Server? { server(id: selectedServerID) }

    private func server(id: String?) -> Server? {
        subs.subscriptions.lazy.flatMap(\.servers).first { $0.id == id }
    }

    var canConnect: Bool {
        isAuto ? !xrayServers.isEmpty : selectedServer != nil
    }

    var bypassDomains: [String] { rows("bypassDomains") }
    var bypassApps: [String] { rows("bypassApps") }

    private func rows(_ key: String) -> [String] {
        (defaults.string(forKey: key) ?? "")
            .split(separator: "\n")
            .map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    private func subscription(of server: Server) -> Subscription? {
        subs.subscriptions.first { $0.servers.contains { $0.id == server.id } }
    }

    // What ping measures and Auto picks from: a sing-box config an earlier build stored cannot connect.
    private var xrayServers: [Server] {
        subs.subscriptions.flatMap { sub in
            sub.servers.filter { ($0.engine ?? sub.engine) == .xray }
        }
    }

    // bool(forKey:) reports false for a key that was never written, which would silently
    // disable bypass on first launch — the @AppStorage default is true. Each domain is normalized
    // on its own: an older build stored them as typed, and a row that does not normalize is
    // flagged on the Routing page and left out.
    private var activeBypass: Bypass {
        guard defaults.object(forKey: "bypassEnabled") as? Bool ?? true else { return Bypass() }
        return Bypass(domains: Set(bypassDomains.compactMap(BypassService.normalizeDomain)), apps: Set(bypassApps))
    }

    // MARK: - Lifecycle

    func bootstrap() async {
        setup.checkAll()
        async let location: Void = loc.detect()
        async let feeds: Void = refreshFeeds(subs.subscriptions.filter { !$0.isManual })
        _ = await (location, feeds)

        if defaults.bool(forKey: "autoConnect"), !pm.isRunning, canConnect {
            connect()
        }

        isBootstrapped = true
        startUpdateChecks()
        startFeedRefreshes()
    }

    func connect() {
        guard !updateHolds() else { return }
        guard !isAuto else {
            connectAuto()
            return
        }
        guard let server = selectedServer else {
            pm.logError("[Error: no server selected]")
            return
        }
        start(server, auto: false)
    }

    // During the download a session started now would be stopped again for the swap. Asked at the
    // click and again at the start: an Auto connect measures first, and the download may begin
    // meanwhile.
    private func updateHolds() -> Bool {
        guard updater.state == .installing else { return false }
        pm.log(ProcessManager.updateHoldMessage)
        return true
    }

    private func start(_ server: Server, auto: Bool) {
        // A session already up is not replaced, and must keep naming its own server.
        guard !updateHolds(), !pm.isRunning, let sub = subscription(of: server) else { return }
        // Every server runs on xray. A sing-box config an earlier build stored is rebuilt by its
        // feed's next refresh; a manual one has to be added again.
        guard (server.engine ?? sub.engine) == .xray else {
            pm.logError(sub.isManual
                ? "[Error: \(server.name) is a sing-box config — add it again as a link or an xray config]"
                : "[Error: \(server.name) is still a sing-box config — refresh \(sub.name) to rebuild it]")
            return
        }
        activeServer = server
        activeIsAuto = auto
        deadStreak = nil
        pm.connect(
            config: server.config,
            xrayPath: ProcessManager.findBinary("xray") ?? "",
            bypass: activeBypass
        )
    }

    func disconnect() {
        pickTask?.cancel()
        pickTask = nil
        pm.disconnect()
    }

    func removeSubscription(_ id: UUID) {
        if subs.subscriptions.first(where: { $0.id == id })?
            .servers.contains(where: { $0.id == selectedServerID }) == true {
            selectedServerID = ""
        }
        subs.removeSubscription(id)
    }

    // A run under way — Auto's — already measures every server; starting over would kill its engines.
    func pingAll() {
        guard isBootstrapped, !ping.isRunning else { return }
        ping.start(xrayServers)
    }

    // Not gated on isRunning: a reconnect pending after wake has to pick the change up too.
    func routingChanged() {
        pm.reconnect(bypass: activeBypass)
    }

    // MARK: - Auto
    //
    // "Auto" stays on one server and leaves it only when it stops answering, because sites sign out
    // when the exit address changes (owner, 2026-11-09). A move is a reconnect to one server, so
    // the address changes only then; a server chosen by hand is never left.

    static let autoServerID = "auto"
    var isAuto: Bool { selectedServerID == Self.autoServerID }

    // The server the session was started with, kept as it was: a refresh that drops it from its
    // feed does not stop the watch from leaving it. Whether Auto started it is the session's, not
    // the selection's: a tap only selects, so Auto picked while on a hand-picked server leaves it be.
    private(set) var activeServer: Server?
    private var lastAutoServerID: String? {
        didSet { defaults.set(lastAutoServerID, forKey: "lastAutoServerID") }
    }
    private(set) var activeIsAuto = false
    private var pickTask: Task<Void, Never>?
    private var watchTask: Task<Void, Never>?
    // The watch's reconnects for a dead server — the server it went to, when, and how many came
    // within 5 minutes of the one before. It outlives a reconnect, which the watch does not, and a
    // connect clears it, so it never reaches into another session.
    private var deadStreak: (serverID: String, at: Date, count: Int)?

    // An Auto connect still measuring, before any session exists.
    var isPicking: Bool { pickTask != nil }

    // What an Auto connect goes to: the server it was last connected to, else the fastest. That one
    // is passed over only for having failed its ping, not for a run that has yet to reach it, and an
    // xhttp one only for a server of any other kind that answers.
    var autoPick: Server? {
        let best = fastest(excluding: nil)
        guard let last = server(id: lastAutoServerID), ping.results[last.id] != .failed,
              last.transport != "xhttp" || best?.transport ?? "xhttp" == "xhttp" else { return best }
        return last
    }

    // The lowest ping on record, the first in the list on a tie. xhttp only when nothing else
    // answers: a single-request ping cannot see how those servers stall under a page (canon).
    private func fastest(excluding excludedID: String?) -> Server? {
        let answering = xrayServers
            .filter { $0.id != excludedID }
            .compactMap { server in delay(of: server).map { (server, $0) } }
        let steady = answering.filter { $0.0.transport != "xhttp" }
        return (steady.isEmpty ? answering : steady).min { $0.1 < $1.1 }?.0
    }

    func delay(of server: Server) -> Int? {
        guard case .delay(let milliseconds) = ping.results[server.id] else { return nil }
        return milliseconds
    }

    private func connectAuto() {
        guard pickTask == nil, !pm.isRunning else { return }
        pickTask = Task {
            // Older than 10 minutes, none, or none that answered: measured first.
            if autoPick == nil || ping.isRunning || ping.lastFinished.map({ Date().timeIntervalSince($0) > 600 }) ?? true {
                pm.log("[Auto: measuring every server...]")
                await ping.run(xrayServers)
            }
            guard !Task.isCancelled else { return }
            pickTask = nil
            guard let server = autoPick else {
                pm.logError("[Auto: no server answered — not connecting]")
                return
            }
            pm.log("[Auto: \(server.name), \(delay(of: server) ?? 0) ms]")
            start(server, auto: true)
        }
    }

    // A probe through the tunnel every 10 s, and one at once after a failure to confirm it. Two
    // that fail in a row, and every server is measured. Auto sessions only.
    private func watchTunnel() -> Task<Void, Never> {
        Task {
            var failed = 0
            while !Task.isCancelled {
                // Stopped during sleep, as the restart's delay is: at wake that restart is the one
                // that runs, not a probe through a network still coming up.
                try? await Task.sleep(for: failed > 0 ? .seconds(1) : .seconds(10), clock: .suspending)
                guard !Task.isCancelled, let server = activeServer else { return }
                let answered = await PingService.probeTunnel()
                guard !Task.isCancelled else { return }
                failed = answered ? 0 : failed + 1
                if failed >= 2 {
                    failed = 0
                    await leaveDead(server)
                }
            }
        }
    }

    // A dead server that still answers a ping is reconnected to — the network blinked or the session
    // broke, not the server. Dead again within 5 minutes of that, the next best is taken; when it is
    // the only one that answers, it is reconnected to after 30 s (owner, 2026-10-30). Deaths that
    // keep coming after that wait 30, 60, then 120 s before each measurement, so a fault no server
    // can fix — on this Mac's side — cannot tear the tunnel down every half minute.
    private func leaveDead(_ server: Server) async {
        let streak = deadStreak.flatMap { Date().timeIntervalSince($0.at) < 300 ? $0 : nil }
        if let streak, streak.count >= 2 {
            let pause = min(30 << (streak.count - 2), 120)
            pm.logError("[Auto: \(server.name) stopped answering again — waiting \(pause) s]")
            try? await Task.sleep(for: .seconds(pause), clock: .suspending)
            guard !Task.isCancelled, pm.isTunnelUp else { return }
        }
        guard await measureForMove("\(server.name) stopped answering") else { return }
        // The office network blinks for seconds at a time: a tunnel that answers again by now keeps
        // its connections rather than lose them all to a reconnect.
        if await PingService.probeTunnel() {
            guard !Task.isCancelled else { return }
            pm.log("[Auto: \(server.name) answers again — staying on it]")
            return
        }
        guard !Task.isCancelled, pm.isTunnelUp else { return }
        let justRetried = streak?.serverID == server.id
        guard let best = nextServer(after: server, justRetried: justRetried) else {
            pm.logError("[Auto: no server answered — staying on \(server.name)]")
            // The network itself is likely down; measuring again at once would only repeat that.
            try? await Task.sleep(for: .seconds(30), clock: .suspending)
            return
        }
        let message: String
        if best.id != server.id {
            message = "[Auto: moving to \(best.name), \(delay(of: best) ?? 0) ms]"
        } else if justRetried {
            if streak.map({ $0.count < 2 }) ?? true {
                pm.logError("[Auto: no better server than \(server.name) answers — reconnecting to it in 30 s]")
                try? await Task.sleep(for: .seconds(30), clock: .suspending)
                guard !Task.isCancelled, pm.isTunnelUp else { return }
            }
            message = "[Auto: reconnecting to \(server.name)]"
        } else {
            message = "[Auto: \(server.name) still answers a ping — reconnecting to it]"
        }
        guard pm.reconnect(config: best.config, message) else { return }
        activeServer = best
        deadStreak = (best.id, Date(), (streak?.count ?? 0) + 1)
    }

    // The server itself while it still answers, another once it has just been retried, and of two
    // kinds never the xhttp one. A server its feed dropped keeps its old result: it counts as gone.
    private func nextServer(after server: Server, justRetried: Bool) -> Server? {
        let inFeed = xrayServers.contains { $0.id == server.id }
        let alive = inFeed && delay(of: server) != nil ? server : nil
        let other = fastest(excluding: server.id)
        guard let alive, let other else { return alive ?? other }
        if (alive.transport == "xhttp") != (other.transport == "xhttp") {
            return other.transport == "xhttp" ? alive : other
        }
        return justRetried ? other : alive
    }

    // A fresh run: one started before the failure would vouch for the server. False when the
    // session ended meanwhile.
    private func measureForMove(_ reason: String) async -> Bool {
        pm.logError("[Auto: \(reason) — measuring every server...]")
        await ping.runFresh(xrayServers)
        return !Task.isCancelled && pm.isTunnelUp
    }

    // MARK: - Feeds

    // Every feed at launch, then each once its own interval has passed: the app lives in the menu
    // bar for weeks. Asked hourly, so a Mac woken past the interval refreshes within the hour, and
    // a feed that is down is tried again an hour later.
    private func startFeedRefreshes() {
        Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.refreshDueFeeds() }
        }
    }

    // A feed refreshing by hand right now is left to that refresh.
    private func refreshDueFeeds() async {
        let refreshing = subs.refreshingIDs
        await refreshFeeds(subs.subscriptions.filter { $0.isRefreshDue && !refreshing.contains($0.id) })
    }

    // Side by side: one unreachable feed at a 15 s timeout would hold up auto-connect behind the rest.
    private func refreshFeeds(_ feeds: [Subscription]) async {
        await withTaskGroup(of: Void.self) { group in
            for feed in feeds {
                group.addTask { await self.refreshFeed(feed) }
            }
        }
    }

    private func refreshFeed(_ feed: Subscription) async {
        guard await subs.refreshSubscription(feed.id) else {
            pm.logError("[\(feed.name) did not refresh — its servers are unchanged]")
            return
        }
        let count = subs.subscriptions.first { $0.id == feed.id }?.servers.count ?? 0
        pm.log("[\(feed.name) refreshed — \(count) server(s)]")
    }

    // MARK: - Updates

    // Once after launch, then asked hourly and due a day after the last answer: the app lives in
    // the menu bar for weeks at a time. The first check waits out the TUN coming up under an
    // auto-connect.
    private func startUpdateChecks() {
        Task {
            try? await Task.sleep(for: .seconds(15))
            await updater.checkIfDue()
        }
        Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.updater.checkIfDue() }
        }
    }

    // disconnect() also cancels a pending start or restart, which would otherwise bring engines
    // up while the app is on its way out. The swap waits for this process to exit.
    func installUpdate() {
        Task {
            // Held from the stop on, not during the download: a wake or a routing restart then is
            // still the user's tunnel, and should the update fail it has to come back. Only the
            // install that set the hold releases it — a second one, refused, never set it.
            var held = false
            var resume: (() -> Void)?
            let handedOver = await updater.install {
                held = true
                // The session it stops comes back as it was, not as the selection reads now: Auto
                // picks again, a hand-picked server is looked up afresh — a refresh during the
                // download may have changed or dropped it, and then the selection connects.
                if isPicking || (pm.isSessionPending && activeIsAuto) {
                    resume = { self.connectAuto() }
                } else if pm.isSessionPending {
                    let id = activeServer?.id
                    resume = { self.server(id: id).map { self.start($0, auto: false) } ?? self.connect() }
                }
                pm.connectHold = ProcessManager.updateHoldMessage
                disconnect()
                return await pm.awaitTeardown(timeout: .seconds(30))
            }
            // Its own hold only: a quit that began meanwhile holds connects until the app is gone.
            if handedOver {
                quit()
            } else if held, pm.connectHold == ProcessManager.updateHoldMessage {
                pm.connectHold = nil
                resume?()
            }
        }
    }

    // MARK: - Location polling

    private func startLocationTimer() {
        locationTask?.cancel()
        locationTimer?.invalidate()
        locationTask = redetectLocation()
        locationTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.loc.detect() }
        }
    }

    // TUN takes a while to carry traffic, so keep re-checking until the public IP moves.
    private func redetectLocation() -> Task<Void, Never> {
        Task {
            for delay in [3, 5, 10] {
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled else { return }
                let oldIP = loc.ip
                await loc.detect()
                if loc.ip != oldIP { break }
            }
        }
    }

    // The tunnel coming up starts the uptime, the speed monitor and the location polling, and going
    // down stops them — a connect, a restart and an engine's exit alike. A view cannot watch this:
    // views come and go with the window.
    private func observeTunnel() {
        withObservationTracking {
            _ = pm.isTunnelUp
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                tunnelChanged()
                observeTunnel()
            }
        }
    }

    private func tunnelChanged() {
        guard pm.isTunnelUp != tunnelWasUp else { return }
        tunnelWasUp = pm.isTunnelUp
        if tunnelWasUp {
            connectedAt = Date()
            net.start()
            startLocationTimer()
            if activeIsAuto {
                lastAutoServerID = activeServer?.id
                watchTask = watchTunnel()
            }
        } else {
            connectedAt = nil
            watchTask?.cancel()
            watchTask = nil
            net.stop()
            locationTimer?.invalidate()
            locationTimer = nil
            locationTask?.cancel()
            locationTask = redetectLocation()
        }
    }
}
