import NotebookCore
import SwiftUI

struct PagesView: View {
    @ObservedObject var model: EditorModel
    @Environment(\.dismiss) private var dismiss
    @State private var deleting: Page?

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 20)], spacing: 24) {
                        ForEach(Array(model.notebook.pages.enumerated()), id: \.element.id) { index, page in
                            Button {
                                model.go(to: page.id)
                                dismiss()
                            } label: { cell(page, number: index + 1) }
                                .buttonStyle(.plain)
                                .contextMenu { actions(page, index) }
                        }
                    }
                    .padding(24)
                }
                .onAppear { proxy.scrollTo(model.pageID, anchor: .center) }
            }
            .navigationTitle("Pages")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .alert("Delete Page?", isPresented: isPresent($deleting), presenting: deleting) { page in
                Button("Delete", role: .destructive) { model.delete(page.id) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in Text("The page and everything on it will be permanently deleted.") }
        }
    }

    private func cell(_ page: Page, number: Int) -> some View {
        VStack(spacing: 6) {
            Thumbnail(page: page, renderer: model.renderer)
                .overlay {
                    RoundedRectangle(cornerRadius: 4).stroke(
                        page.id == model.pageID ? Color.accentColor : .gray.opacity(0.4),
                        lineWidth: page.id == model.pageID ? 3 : 1)
                }
            Text("\(number)").font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func actions(_ page: Page, _ index: Int) -> some View {
        Button("Duplicate", systemImage: "plus.square.on.square") { model.duplicate(page.id) }
        Button("Move Earlier", systemImage: "arrow.left") { model.move(page.id, by: -1) }.disabled(index == 0)
        Button("Move Later", systemImage: "arrow.right") { model.move(page.id, by: 1) }
            .disabled(index == model.notebook.pages.count - 1)
        Button("Delete", systemImage: "trash", role: .destructive) { deleting = page }
            .disabled(model.notebook.pages.count == 1)
    }
}

private struct Thumbnail: View {
    let page: Page
    let renderer: PageRenderer
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Color.white
            if let image { Image(uiImage: image).resizable() }
        }
        .aspectRatio(page.size.width / page.size.height, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .task(id: page) {
            let page = page, renderer = renderer
            image = await Task.detached { renderer.thumbnail(of: page, width: 200) }.value
        }
    }
}
