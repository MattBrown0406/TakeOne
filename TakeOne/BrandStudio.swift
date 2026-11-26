import PhotosUI
import SwiftUI
import ImageIO

struct BrandStudio: View {
    @EnvironmentObject private var library: Library
    @Environment(\.dismiss) private var dismiss
    @State private var draft: BrandKit
    @State private var shape: FrameShape
    @State private var logo: PhotosPickerItem?
    @State private var message = ""
    @State private var loading = false
    let apply: (BrandKit?) -> Bool
    init(cut: Cut, apply: @escaping (BrandKit?) -> Bool) {
        _draft = State(initialValue: cut.brand ?? BrandKit()); _shape = State(initialValue: cut.shape); self.apply = apply
    }
    private func placement<T>(_ path: WritableKeyPath<BrandPlacement, T>) -> Binding<T> {
        Binding(get: { draft.placement(shape)[keyPath: path] }, set: {
            var place = draft.placement(shape); place[keyPath: path] = $0; draft.placements[shape.rawValue] = place
        })
    }
    private var color: Binding<Color> {
        Binding(get: { Color(red: Double(draft.rgb >> 16 & 255)/255, green: Double(draft.rgb >> 8 & 255)/255, blue: Double(draft.rgb & 255)/255) }, set: {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            if UIColor($0).getRed(&r, green: &g, blue: &b, alpha: &a) { draft.rgb = Int((r*255).rounded()) << 16 | Int((g*255).rounded()) << 8 | Int((b*255).rounded()) }
        })
    }
    var body: some View {
        NavigationStack {
            Form {
                if let saved = library.catalog.brands, !saved.isEmpty {
                    Section("Saved kits") {
                        ForEach(saved) { kit in
                            Button("Apply " + kit.name) { finish(kit) }
                        }
                        Menu("Edit a saved kit") { ForEach(saved) { kit in Button(kit.name) { draft = kit } } }
                    }
                }
                Section("Kit") {
                    TextField("Kit name", text: $draft.name)
                    Picker("Subtitle font", selection: $draft.font) { ForEach(SubtitleFont.allCases, id: \.self) { Text($0.rawValue) } }
                    ColorPicker("Text color", selection: color, supportsOpacity: false)
                    TextField("End card text (optional)", text: $draft.endCard, axis: .vertical)
                    if let data = draft.logo, let image = UIImage(data: data) {
                        Image(uiImage: image).resizable().scaledToFit().frame(height: 50)
                        Button("Remove logo") { draft.logo = nil }
                    }
                    PhotosPicker("Choose logo", selection: $logo, matching: .images)
                }
                Section("Placement by format") {
                    Picker("Format", selection: $shape) { ForEach(FrameShape.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
                    Picker("Logo corner", selection: placement(\.corner)) { ForEach(LogoCorner.allCases, id: \.self) { Text($0.rawValue) } }
                    ValueSlider(title: "Subtitle height", value: placement(\.baseline), range: 0.04...0.76, display: "\(Int(draft.placement(shape).baseline * 100))%")
                }
                Section {
                    Button("Save kit and apply") {
                        guard library.saveBrand(draft) else { message = library.error ?? "Unable to save kit."; return }
                        finish(draft)
                    }.disabled(draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button("New kit") { draft = BrandKit() }
                    Button("Remove branding from this cut") { finish(nil) }
                    if !message.isEmpty { Text(message) }
                }
            }.disabled(loading).navigationTitle("Brand kits")
            .toolbar { Button("Close") { dismiss() } }
        }.task(id: logo) {
            guard let logo else { return }
            loading = true; defer { loading = false }
            do {
                guard let data = try await logo.loadTransferable(type: Data.self),
                      let source = CGImageSourceCreateWithData(data as CFData, nil),
                      let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 320] as CFDictionary),
                      let png = UIImage(cgImage: cg).pngData(), png.count <= 524288 else { throw StudioError("Choose a smaller logo image.") }
                try Task.checkCancellation()
                draft.logo = png
            } catch { if !Task.isCancelled { message = error.localizedDescription } }
        }
    }
    private func finish(_ kit: BrandKit?) {
        if apply(kit) { dismiss() } else { message = library.error ?? "Unable to apply kit." }
    }
}
