import SwiftUI
import WatchKit

@main
struct TakeOneWatchApp: App {
    @StateObject private var remote = WatchRemote.shared
    var body: some Scene {
        WindowGroup {
            ScrollView {
                VStack(spacing: 8) {
                    if remote.reachable && remote.state.available {
                        Text(remote.state.countdown > 0 ? "\(remote.state.countdown)" : remote.state.recording ? "Recording" : "Studio ready").font(.headline)
                        Button(remote.state.countdown > 0 ? "Cancel countdown" : remote.state.recording ? "Stop recording" : "Record take") {
                            remote.send(remote.state.countdown > 0 ? .cancelCountdown : remote.state.recording ? .stop : .start)
                        }.tint(.red).disabled(remote.state.busy)
                        Button(remote.state.scrolling ? "Pause prompter" : "Resume prompter") { remote.send(remote.state.scrolling ? .pause : .play) }
                        HStack {
                            Button { remote.send(.slower) } label: { Image(systemName: "minus") }.accessibilityLabel("Slower")
                            Text("\(remote.state.speed)").monospacedDigit().accessibilityLabel("\(remote.state.speed) words per minute")
                            Button { remote.send(.faster) } label: { Image(systemName: "plus") }.accessibilityLabel("Faster")
                        }
                        if remote.state.recording { Button("Mark good moment") { remote.send(.mark) } }
                    } else { Text("Open Studio on your paired iPhone.").multilineTextAlignment(.center) }
                    if !remote.message.isEmpty { Text(remote.message).font(.footnote) }
                }
            }
            .onChange(of: remote.state.countdown) { _, value in
                if remote.reachable && value > 0 { WKInterfaceDevice.current().play(.click) }
            }
            .onChange(of: remote.state.recording) { _, value in
                if remote.reachable { WKInterfaceDevice.current().play(value ? .start : .stop) }
            }
        }
    }
}
