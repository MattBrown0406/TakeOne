import SwiftUI
import WatchConnectivity

struct RemoteState: Codable, Equatable {
    var available = false
    var recording = false
    var scrolling = false
    var countdown = 0
    var speed = 125
    var busy = false
}
enum RemoteAction: String {
    case start, stop, cancelCountdown, pause, play, faster, slower, mark, refresh
}

/// Live-only commands prevent a delayed tap from starting a later recording.
final class WatchRemote: NSObject, ObservableObject, WCSessionDelegate {
    static let shared = WatchRemote()
    @Published private(set) var state = RemoteState()
    @Published private(set) var reachable = false
    @Published var message = ""
    var handle: ((RemoteAction) -> Bool)?
    private var lastUpdate = 0.0
    private let link: WCSession? = WCSession.isSupported() ? .default : nil
    override init() {
        super.init(); link?.delegate = self; link?.activate()
    }
    func publish(_ next: RemoteState) {
        state = next
        #if os(iOS)
        guard let link, link.activationState == .activated, link.isPaired, link.isWatchAppInstalled else { return }
        let packet = packet()
        try? link.updateApplicationContext(packet)
        if link.isReachable { link.sendMessage(packet, replyHandler: nil) }
        #endif
    }
    private func packet() -> [String: Any] {
        ["state": (try? JSONEncoder().encode(state)) ?? Data(), "sent": Date().timeIntervalSince1970]
    }
    private func receive(_ value: [String: Any]) {
        #if os(watchOS)
        guard let sent = value["sent"] as? Double, sent >= lastUpdate,
              let data = value["state"] as? Data, let next = try? JSONDecoder().decode(RemoteState.self, from: data) else { return }
        lastUpdate = sent; state = next
        #endif
    }
    func send(_ action: RemoteAction) {
        guard let link, link.activationState == .activated, link.isReachable else { message = "Open Studio on the paired iPhone."; return }
        link.sendMessage(["command": action.rawValue, "time": Date().timeIntervalSince1970], replyHandler: { reply in
            DispatchQueue.main.async {
                self.receive(reply)
                self.message = reply["ok"] as? Bool == true ? (action == .mark ? "Moment marked" : "") : "Studio is unavailable for that action."
            }
        }, errorHandler: { error in DispatchQueue.main.async { self.message = error.localizedDescription } })
    }
    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        DispatchQueue.main.async { self.connected(session); if let error { self.message = error.localizedDescription } }
    }
    func sessionReachabilityDidChange(_ session: WCSession) { DispatchQueue.main.async { self.connected(session) } }
    private func connected(_ session: WCSession) {
        reachable = session.isReachable
        #if os(iOS)
        publish(state)
        #else
        receive(session.receivedApplicationContext)
        if reachable { send(.refresh) }
        #endif
    }
    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        DispatchQueue.main.async { self.receive(applicationContext) }
    }
    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        DispatchQueue.main.async { self.receive(message) }
    }
    func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        DispatchQueue.main.async {
            var ok = false
            if let raw = message["command"] as? String, let action = RemoteAction(rawValue: raw),
               let sent = message["time"] as? Double, abs(Date().timeIntervalSince1970 - sent) < 10 {
                ok = action == .refresh || self.handle?(action) == true
            }
            replyHandler(self.packet().merging(["ok": ok]) { _, new in new })
        }
    }
    #if os(iOS)
    func sessionDidBecomeInactive(_ session: WCSession) {}
    func sessionDidDeactivate(_ session: WCSession) { session.activate() }
    #endif
}
