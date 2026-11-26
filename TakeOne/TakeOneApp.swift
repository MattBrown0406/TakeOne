import SwiftUI

enum Desk: String, CaseIterable {
    case studio = "Studio", scripts = "Scripts", cuts = "Cuts"
    var symbol: String {
        switch self { case .studio: return "video.fill"; case .scripts: return "text.alignleft"; case .cuts: return "film.stack" }
    }
}

@MainActor
final class OrientationDelegate: NSObject, UIApplicationDelegate {
    static var mask: UIInterfaceOrientationMask = .allButUpsideDown
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask { Self.mask }

    static func setEditing(_ editing: Bool) {
        mask = editing ? .portrait : .allButUpsideDown
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first(where: { $0.activationState == .foregroundActive }),
              let root = scene.keyWindow?.rootViewController else { return }
        var controller: UIViewController? = root
        while let current = controller {
            current.setNeedsUpdateOfSupportedInterfaceOrientations()
            controller = current.presentedViewController
        }
        if editing { scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) }
    }
}

@main
struct TakeOneApp: App {
    @UIApplicationDelegateAdaptor(OrientationDelegate.self) private var orientation
    @StateObject private var library = Library()
    @StateObject private var cloud = CloudLibrary()
    var body: some Scene { WindowGroup { WorkspaceView().environmentObject(library).environmentObject(cloud).preferredColorScheme(.dark).tint(.lime) } }
}

struct WorkspaceView: View {
    @EnvironmentObject var library: Library
    @StateObject private var camera = Camera()
    @State private var desk: Desk = .studio
    @State private var editor: Cut?
    @State private var capturing = false
    @Environment(\.verticalSizeClass) var vertical
    private var navigation: some View {
        ForEach(Desk.allCases, id: \.self) { item in
            Button {
                desk = item
            } label: {
                VStack(spacing: 4) {
                    Image(systemName: item.symbol).font(.system(size: 18, weight: .semibold))
                    Text(item.rawValue).font(.caption2.weight(.semibold))
                }.foregroundStyle(desk == item ? Color.lime : .muted).frame(maxWidth: .infinity).padding(.vertical, 6)
            }.accessibilityAddTraits(desk == item ? .isSelected : [])
        }
    }
    var body: some View {
        let landscape = vertical == .compact
        let layout = landscape ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
        let bar = landscape ? AnyLayout(VStackLayout(spacing: 14)) : AnyLayout(HStackLayout(spacing: 0))
        layout {
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            if !capturing {
                Divider()
                bar { navigation }.frame(width: landscape ? 66 : nil).padding(.top, landscape ? 0 : 3)
            }
        }.background(Color.ink.ignoresSafeArea()).foregroundStyle(.white)
            .fullScreenCover(item: $editor, onDismiss: {
                OrientationDelegate.setEditing(false)
                library.finishEditing()
            }) { cut in EditorView(initial: cut).environmentObject(library).onAppear { OrientationDelegate.setEditing(true) } }
            .onChange(of: camera.finished?.url) { _, _ in
                guard let take = camera.finished else { return }
                camera.finished = nil
                Task {
                    do {
                        var (clip, shape, definition) = try await inspectMovie(take.url, grade: take.grade)
                        clip.moments = take.moments
                        let cut = Cut(name: take.name, clips: [clip], shape: shape, definition: definition, recordedScript: take.script, takeSource: take.script == nil ? nil : clip)
                        if library.save(cut) { desk = .cuts; editor = cut }
                    } catch { library.error = error.localizedDescription }
                }
            }
            .alert("Take One", isPresented: Binding(get: { library.error != nil || camera.message != nil }, set: { if !$0 { library.error = nil; camera.message = nil } })) {
                Button("OK") { library.error = nil; camera.message = nil }
            } message: { Text(library.error ?? camera.message ?? "") }
    }
    @ViewBuilder var content: some View {
        switch desk {
        case .studio: StudioView(camera: camera, capturing: $capturing) { desk = .scripts }
        case .scripts: ScriptsView { desk = .studio }
        case .cuts: CutsView(open: { editor = $0 })
        }
    }
}
