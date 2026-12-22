import NotebookCore
import PhotosUI
import SwiftUI

struct EditorView: View {
    @StateObject private var model: EditorModel
    @AppStorage("allowsFingerDrawing") private var allowsFinger = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var showsPages = false
    @State private var importsPDF = false
    @State private var picksPhoto = false
    @State private var photo: PhotosPickerItem?
    @State private var shared: SharedFile?

    init(notebook: Notebook, library: Library) {
        _model = StateObject(wrappedValue: EditorModel(notebook: notebook, library: library))
    }

    var body: some View {
        NavigationStack {
            PageCanvas(model: model, allowsFinger: allowsFinger, snapsShapes: model.snapsShapes,
                       editsItems: model.editsItems)
                .id(model.pageID)
                .ignoresSafeArea(.container, edges: [.horizontal, .bottom])
                .ignoresSafeArea(.keyboard)
                .overlay(alignment: .top) { bars }
                .overlay {
                    if model.isBusy {
                        ProgressView().controlSize(.large).padding(32)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                    }
                }
                .navigationTitle(model.notebook.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbarBackground(.visible, for: .navigationBar)
                .toolbar { toolbar }
        }
        .sheet(isPresented: $showsPages) { PagesView(model: model) }
        .sheet(item: $shared) { ShareSheet(url: $0.url) }
        .fileImporter(isPresented: $importsPDF, allowedContentTypes: [.pdf]) { result in
            switch result {
            case .success(let url): Task { await model.insertPDF(url) }
            case .failure(let error): model.errorMessage = error.localizedDescription
            }
        }
        .photosPicker(isPresented: $picksPhoto, selection: $photo, matching: .images)
        .onChange(of: photo) { _, item in
            guard let item else { return }
            photo = nil
            Task {
                do {
                    if let data = try await item.loadTransferable(type: Data.self) { await model.addImage(data) }
                } catch {
                    model.errorMessage = error.localizedDescription
                }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { model.saveEverything() }
        }
        .alert("Something Went Wrong", isPresented: isPresent($model.errorMessage)) {
            Button("OK") {}
        } message: { Text(model.errorMessage ?? "") }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarLeading) {
            Button("Notebooks", systemImage: "chevron.left") {
                model.close()
                dismiss()
            }
            Button("Pages", systemImage: "square.grid.2x2") {
                model.saveEverything() // Thumbnails are drawn from what is on disk.
                showsPages = true
            }
            Button("Undo", systemImage: "arrow.uturn.backward") { model.undo() }
            Button("Redo", systemImage: "arrow.uturn.forward") { model.redo() }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button("Previous Page", systemImage: "chevron.up") { model.turnPage(forward: false) }
                .disabled(model.pageIndex == 0)
            Text("\(model.pageIndex + 1) / \(model.notebook.pages.count)").font(.callout.monospacedDigit())
            Button("Next Page", systemImage: "chevron.down") { model.turnPage(forward: true) }
            Toggle("Snap Shapes", systemImage: "square.on.circle", isOn: $model.snapsShapes)
            Toggle("Edit Text and Images", systemImage: "character.cursor.ibeam", isOn: $model.editsItems)
            AudioMenu(model: model, audio: model.audio)
            Menu("More", systemImage: "ellipsis.circle") {
                Section("Insert") {
                    Button("Text Box", systemImage: "textbox") { model.addText() }
                    Button("Photo", systemImage: "photo") { picksPhoto = true }
                    Button("PDF Pages", systemImage: "doc.richtext") { importsPDF = true }
                    Menu("Blank Page", systemImage: "doc.badge.plus") {
                        ForEach(PageTemplate.allCases, id: \.self) { template in
                            Button(template.rawValue.capitalized) { model.addPage(template) }
                        }
                    }
                }
                Section {
                    Button("Export as PDF", systemImage: "square.and.arrow.up") {
                        Task { if let url = await model.exportPDF() { shared = SharedFile(url: url) } }
                    }
                    Toggle("Draw with Finger", systemImage: "hand.draw", isOn: $allowsFinger)
                }
            }
        }
    }

    // MARK: Floating bars

    private var bars: some View {
        VStack(spacing: 10) {
            AudioBar(audio: model.audio, onClose: model.closePlayer)
            if model.editsItems { ItemBar(model: model) }
        }
        .padding(.top, 10)
    }
}

/// Hosts the page. SwiftUI only creates it and passes modes on; it takes no part in drawing.
private struct PageCanvas: UIViewControllerRepresentable {
    let model: EditorModel
    let allowsFinger: Bool
    let snapsShapes: Bool
    let editsItems: Bool

    func makeUIViewController(context: Context) -> PageViewController { model.makeController() }

    func updateUIViewController(_ controller: PageViewController, context: Context) {
        controller.configure(allowsFinger: allowsFinger, snapsShapes: snapsShapes, editsItems: editsItems)
    }
}

private struct ItemBar: View {
    @ObservedObject var model: EditorModel
    private let colors = ["#000000", "#D9483B", "#2F6FDE", "#2E9E6B"]

    var body: some View {
        HStack(spacing: 18) {
            if model.selectedItem == nil {
                Text("Tap an item to select it").font(.callout).foregroundStyle(.secondary)
                Button("Add Text", systemImage: "textbox") { model.addText() }
            } else {
                if let text = model.selectedText {
                    Button("Smaller", systemImage: "textformat.size.smaller") {
                        model.editText { $0.fontSize = max(8, $0.fontSize - 2) }
                    }
                    Button("Larger", systemImage: "textformat.size.larger") {
                        model.editText { $0.fontSize = min(120, $0.fontSize + 2) }
                    }
                    ForEach(colors, id: \.self) { hex in
                        Button { model.editText { $0.colorHex = hex } } label: {
                            Circle().fill(Color(uiColor: UIColor(hex: hex))).frame(width: 22, height: 22)
                                .overlay { if text.colorHex == hex { Circle().stroke(.primary, lineWidth: 2).padding(-4) } }
                        }
                        .accessibilityLabel("Text color")
                    }
                }
                Button("Delete", systemImage: "trash", role: .destructive) { model.removeSelectedItem() }
            }
        }
        .labelStyle(.iconOnly)
        .padding(.horizontal, 18).padding(.vertical, 10)
        .background(.regularMaterial, in: Capsule())
    }
}

private struct AudioMenu: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var audio: AudioController

    var body: some View {
        if audio.recordingSince != nil {
            Button("Stop Recording", systemImage: "stop.circle.fill") { audio.stopRecording() }.tint(.red)
        } else {
            Menu("Audio", systemImage: "mic") {
                Button("Record", systemImage: "record.circle") {
                    model.closePlayer()
                    Task { await audio.startRecording() }
                }
                ForEach(model.notebook.recordings.reversed()) { recording in
                    Menu(recording.startedAt.formatted(date: .abbreviated, time: .shortened)
                        + " · " + recording.duration.clock) {
                        Button("Play with Notes", systemImage: "play") { model.play(recording) }
                        Button("Delete Recording", systemImage: "trash", role: .destructive) {
                            model.deleteRecording(recording)
                        }
                    }
                }
            }
        }
    }
}

private struct AudioBar: View {
    @ObservedObject var audio: AudioController
    let onClose: () -> Void

    var body: some View {
        if let start = audio.recordingSince {
            HStack {
                Image(systemName: "circle.fill").foregroundStyle(.red)
                Text(start, style: .timer).monospacedDigit()
            }
            .padding(.horizontal, 18).padding(.vertical, 10)
            .background(.regularMaterial, in: Capsule())
            .accessibilityLabel("Recording")
        } else if let recording = audio.playing {
            HStack(spacing: 14) {
                Button(audio.isPaused ? "Play" : "Pause", systemImage: audio.isPaused ? "play.fill" : "pause.fill") {
                    audio.togglePlayback()
                }
                Text(audio.time.clock).monospacedDigit()
                Slider(value: Binding(get: { min(audio.time, recording.duration) }, set: { audio.seek(to: $0) }),
                       in: 0...max(recording.duration, 0.1))
                    .frame(maxWidth: 320)
                    .accessibilityLabel("Position")
                Text(recording.duration.clock).monospacedDigit().foregroundStyle(.secondary)
                Button("Close Player", systemImage: "xmark", action: onClose)
            }
            .labelStyle(.iconOnly)
            .padding(.horizontal, 18).padding(.vertical, 8)
            .background(.regularMaterial, in: Capsule())
        }
    }
}

private extension TimeInterval {
    var clock: String {
        let seconds = Int(self)
        return seconds >= 3600
            ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
            : String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}
