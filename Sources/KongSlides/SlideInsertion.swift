import SwiftUI

enum PowerPointPlacement { case afterCurrent, mergeIntoCurrent, append }

struct PowerPointPageImport: Identifiable {
    let id = UUID()
    let deck: Deck
    let name: String
    let target: UUID
}

extension Deck {
    mutating func insertPowerPointPages(_ source: Deck, named name: String, after target: UUID?) -> [UUID] {
        let destination: Int
        if let target {
            guard let anchor = slides.firstIndex(where: { $0.id == target }) else { return [] }
            destination = anchor + 1
        } else {
            destination = slides.count
        }
        let clipboard = SlideClipboard(slides: source.slides, images: source.images, canvas: source.pageCanvas)
        var incoming = clipboard.copies(into: &self, preservingImportReport: true)
        for index in incoming.indices where incoming[index].section.isEmpty { incoming[index].section = name }
        slides.insert(contentsOf: incoming, at: destination)
        return incoming.map(\.id)
    }

    mutating func mergePowerPointPage(_ page: UUID, from source: Deck, onto target: UUID) -> [UUID] {
        guard let destination = slides.firstIndex(where: { $0.id == target }),
              var input = source.slides.first(where: { $0.id == page }),
              !input.objects.isEmpty else { return [] }
        input.originalPDFPage = nil
        let clipboard = SlideClipboard(slides: [input], images: source.images, canvas: source.pageCanvas)
        let objects = clipboard.copies(into: &self).first?.objects ?? []
        slides[destination].objects.append(contentsOf: objects)
        return objects.map(\.id)
    }

    mutating func insertPicture(_ data: Data, pixelSize: CGSize, onto index: Int) -> UUID {
        let canvas = pageCanvas
        let scale = min(canvas.width * 0.72 / max(1, pixelSize.width),
                        canvas.height * 0.72 / max(1, pixelSize.height), 1)
        let width = max(1, pixelSize.width * scale)
        let height = max(1, pixelSize.height * scale)
        let asset = UUID()
        let object = SlideObject(kind: .image, x: (canvas.width - width) / 2,
                                 y: (canvas.height - height) / 2, width: width, height: height, imageID: asset)
        images[asset] = data
        slides[index].objects.append(object)
        return object.id
    }
}

struct PowerPointPageImportView: View {
    let source: PowerPointPageImport
    let insert: (UUID) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selected: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("把 PPTX 对象贴到当前页").font(.title2.bold())
            Text(source.name).foregroundStyle(.secondary)
            HStack(spacing: 14) {
                List(selection: $selected) {
                    ForEach(Array(source.deck.slides.enumerated()), id: \.element.id) { index, page in
                        Text("第 \(index + 1) 页 · \(page.title)").tag(page.id)
                    }
                }.frame(width: 240)
                if let page = selectedPage {
                    SlideSurface(slide: page, images: source.deck.images, canvas: source.deck.pageCanvas)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            Text("插入所选源页的可导入对象。当前页的背景和讲稿保留。")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("插入对象") {
                    if let selected { insert(selected); dismiss() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(selectedPage?.objects.isEmpty != false)
            }
        }.padding(18).frame(width: 685, height: 385)
         .onAppear { selected = source.deck.slides.first?.id }
    }

    private var selectedPage: Slide? { source.deck.slides.first { $0.id == selected } }
}
