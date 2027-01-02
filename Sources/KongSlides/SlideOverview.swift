import AppKit
import Observation
import SwiftUI

@MainActor
@Observable
private final class OverviewDropState {
    var targetID: UUID?
}

@MainActor
private final class OverviewLayoutCache {
    private var cachedSlides: [Slide] = []
    private(set) var indexByID: [UUID: Int] = [:]
    private(set) var orderedIDs: [UUID] = []
    private var cachedSections: [SlideOverviewSection]?
    private(set) var hasNamedSections = false

    @discardableResult
    func sync(with deck: Deck) -> Bool {
        guard cachedSlides != deck.slides else { return hasNamedSections }
        cachedSlides = deck.slides
        var indices = [UUID: Int](minimumCapacity: deck.slides.count)
        var ids = [UUID]()
        ids.reserveCapacity(deck.slides.count)
        var named = false
        for (idx, slide) in deck.slides.enumerated() {
            indices[slide.id] = idx
            ids.append(slide.id)
            if !named && !slide.section.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                named = true
            }
        }
        indexByID = indices
        orderedIDs = ids
        hasNamedSections = named
        cachedSections = nil
        return named
    }

    func sections(for deck: Deck) -> [SlideOverviewSection] {
        sync(with: deck)
        if let cachedSections { return cachedSections }
        let computed = deck.overviewSections()
        cachedSections = computed
        return computed
    }
}

private struct OverviewCardBorderOverlay: View {
    let slideID: UUID
    let isSelected: Bool
    let dropState: OverviewDropState

    var body: some View {
        let isDropTarget = dropState.targetID == slideID
        RoundedRectangle(cornerRadius: 4)
            .strokeBorder(
                isDropTarget ? Color.orange : (isSelected ? Color.accentColor : Color.secondary.opacity(0.22)),
                lineWidth: isDropTarget || isSelected ? 2 : 1
            )
    }
}

struct SlideOverview: View {
    let deck: Deck
    let current: UUID
    let imageCache: SlideImageCache
    let open: (UUID) -> Void
    let reorder: (Set<UUID>, UUID, UUID, Bool) -> Bool
    let setBackup: (Bool, Set<UUID>) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selection: SidebarPageSelection?
    @State private var collapsedSections: Set<UUID> = []
    @State private var dropState = OverviewDropState()
    @State private var layoutCache = OverviewLayoutCache()
    @AppStorage("overviewCardWidth") private var cardWidth = 176.0
    @AppStorage("overviewGroupBySection") private var groupBySection = true

    var body: some View {
        let hasNamedSections = layoutCache.sync(with: deck)
        let showSections = groupBySection && hasNamedSections
        let selectedIDs = selection?.selected ?? []
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text("幻灯片总览").font(.headline)
                Text(selectedIDs.count > 1 ? "共 \(deck.slides.count) 页 · 已选 \(selectedIDs.count) 页" : "共 \(deck.slides.count) 页")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                if hasNamedSections {
                    Divider().frame(height: 16)
                    Toggle("按章节分组", isOn: $groupBySection)
                        .toggleStyle(.checkbox)
                }
                Spacer()
                HStack(spacing: 5) {
                    Image(systemName: "square.grid.3x3")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Slider(value: $cardWidth, in: 120...300, step: 12)
                        .controlSize(.small)
                        .frame(width: 96)
                        .help("调整总览卡片尺寸")
                        .accessibilityLabel("缩略图尺寸")
                    Image(systemName: "square.grid.2x2")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if !selectedIDs.isEmpty {
                    Divider().frame(height: 16)
                    Button("设为备用页") { setBackup(true, selectedIDs) }
                    Button("设为正片") { setBackup(false, selectedIDs) }
                }
                Button("打开选中页") {
                    if let page = selection?.current { open(page); dismiss() }
                }.keyboardShortcut(.defaultAction)
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }

            ScrollViewReader { proxy in
                ScrollView {
                    if showSections {
                        LazyVStack(alignment: .leading, spacing: 16) {
                            ForEach(layoutCache.sections(for: deck)) { section in
                                sectionBlock(section, showSections: showSections)
                            }
                        }
                        .padding(4)
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: cardWidth), spacing: 12)], spacing: 12) {
                            ForEach(deck.slides) { slide in
                                overviewCard(index: layoutCache.indexByID[slide.id] ?? 0, slide: slide, showSections: false)
                            }
                        }
                        .padding(4)
                    }
                }
                .onAppear {
                    if selection == nil {
                        selection = SidebarPageSelection(current: current, selected: [current], anchor: current)
                    }
                    DispatchQueue.main.async {
                        proxy.scrollTo(current, anchor: .center)
                    }
                }
            }
        }
        .padding(18)
        .frame(minWidth: 820, minHeight: 520)
    }

    @ViewBuilder
    private func sectionBlock(_ section: SlideOverviewSection, showSections: Bool) -> some View {
        let isCollapsed = collapsedSections.contains(section.id)
        let sectionIDs = Set(section.entries.map(\.id))
        let allSelected = !sectionIDs.isEmpty && sectionIDs.isSubset(of: selection?.selected ?? [])
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    if isCollapsed { collapsedSections.remove(section.id) }
                    else { collapsedSections.insert(section.id) }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                            .font(.caption.bold())
                            .frame(width: 12)
                        Text(section.displayTitle)
                            .font(.subheadline.bold())
                        Text("\(section.entries.count) 页")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Spacer()

                Button(allSelected ? "取消选章" : "全选本章") {
                    selectSection(section)
                }
                .buttonStyle(.borderless)
                .font(.caption)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            .dropDestination(for: String.self) { values, _ in
                guard let value = values.first,
                      let source = UUID(uuidString: value),
                      let lastSlide = section.entries.last?.slide else { return false }
                return performDrop(source: source, onto: lastSlide.id, adoptSection: true)
            }

            if !isCollapsed {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: cardWidth), spacing: 12)], spacing: 12) {
                    ForEach(section.entries) { entry in
                        overviewCard(index: entry.index, slide: entry.slide, showSections: showSections)
                    }
                }
            }
        }
    }

    private func overviewCard(index: Int, slide: Slide, showSections: Bool) -> some View {
        let isSelected = selection?.selected.contains(slide.id) == true
        let isCurrent = slide.id == current
        return Button {
            let clicks = NSApp.currentEvent?.clickCount ?? 1
            let flags = NSEvent.modifierFlags.intersection([.shift, .command])
            if clicks >= 2 && flags.isEmpty {
                open(slide.id)
                dismiss()
            } else {
                select(slide.id)
            }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                PageThumbnail(input: PageThumbnail.Input(slide, in: deck), cache: imageCache)
                    .equatable()
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .overlay(
                        OverviewCardBorderOverlay(slideID: slide.id, isSelected: isSelected, dropState: dropState)
                    )
                    .opacity(slide.isBackup ? 0.72 : 1.0)
                HStack(spacing: 4) {
                    Text("\(index + 1)")
                        .font(.caption.monospacedDigit().bold())
                        .foregroundStyle(isCurrent ? Color.accentColor : .secondary)
                    Text(slide.title)
                        .font(.caption)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if slide.isBackup {
                        Text("备用")
                            .font(.caption2)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Color.secondary.opacity(0.16), in: Capsule())
                    }
                }
            }
            .padding(6)
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(isSelected ? Color.accentColor.opacity(0.16) : (isCurrent ? Color.accentColor.opacity(0.06) : Color.clear))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .id(slide.id)
        .help("单击选择（⌘ 多选、⇧ 连选），双击直接打开编辑，拖拽可批量调整顺序")
        .contextMenu {
            Button("打开此页") {
                open(slide.id)
                dismiss()
            }
            Divider()
            let targets = effectiveSelection(for: slide.id)
            Button("设为备用页") { setBackup(true, targets) }
            Button("设为正片") { setBackup(false, targets) }
        }
        .draggable(slide.id.uuidString) {
            overviewDragPreview(for: slide, index: index)
        }
        .dropDestination(for: String.self) { values, _ in
            if dropState.targetID == slide.id { dropState.targetID = nil }
            guard let value = values.first, let source = UUID(uuidString: value) else { return false }
            return performDrop(source: source, onto: slide.id, adoptSection: showSections)
        } isTargeted: { targeted in
            if targeted {
                if dropState.targetID != slide.id { dropState.targetID = slide.id }
            } else if dropState.targetID == slide.id {
                dropState.targetID = nil
            }
        }
    }

    @ViewBuilder
    private func overviewDragPreview(for slide: Slide, index: Int) -> some View {
        let count = effectiveSelection(for: slide.id).count
        let width = min(220, max(136, cardWidth * 0.85))
        let height = round(width * deck.pageCanvas.height / max(1, deck.pageCanvas.width))
        ZStack(alignment: .topTrailing) {
            VStack(alignment: .leading, spacing: 4) {
                Color.white
                    .frame(width: width, height: height)
                    .overlay {
                        if let cached = ThumbnailMemoryCache.shared.cachedImage(forSlideID: slide.id) {
                            Image(decorative: cached, scale: 1)
                                .resizable()
                                .interpolation(.medium)
                                .scaledToFit()
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                HStack(spacing: 4) {
                    Text("\(index + 1)")
                        .font(.caption2.monospacedDigit().bold())
                        .foregroundStyle(Color.accentColor)
                    Text(slide.title)
                        .font(.caption2)
                        .lineLimit(1)
                }
                .frame(width: width, alignment: .leading)
            }
            .padding(6)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.accentColor, lineWidth: 1.5))

            if count > 1 {
                Text("共 \(count) 页")
                    .font(.caption2.monospacedDigit().bold())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.accentColor, in: Capsule())
                    .offset(x: 4, y: -4)
            }
        }
    }

    private func effectiveSelection(for clickedID: UUID) -> Set<UUID> {
        if let selected = selection?.selected, selected.contains(clickedID), !selected.isEmpty {
            return selected
        }
        return [clickedID]
    }

    private func performDrop(source: UUID, onto target: UUID, adoptSection: Bool) -> Bool {
        let moving = effectiveSelection(for: source)
        let moved = reorder(moving, source, target, adoptSection)
        if moved {
            selection = SidebarPageSelection(current: source, selected: moving, anchor: source)
        }
        return moved
    }

    private func selectSection(_ section: SlideOverviewSection) {
        let ids = section.entries.map(\.id)
        guard let first = ids.first else { return }
        let set = Set(ids)
        if var currentSelection = selection {
            if set.isSubset(of: currentSelection.selected) && currentSelection.selected.count > set.count {
                currentSelection.selected.subtract(set)
                if !currentSelection.selected.contains(currentSelection.current),
                   let fallback = deck.slides.first(where: { currentSelection.selected.contains($0.id) })?.id {
                    currentSelection.current = fallback
                    currentSelection.anchor = fallback
                }
                selection = currentSelection
            } else {
                selection = SidebarPageSelection(current: first, selected: set, anchor: first)
            }
        } else {
            selection = SidebarPageSelection(current: first, selected: set, anchor: first)
        }
    }

    private func select(_ id: UUID) {
        let flags = NSEvent.modifierFlags
        let mode: SidebarPageSelection.Click = flags.contains(.shift) ? .range : flags.contains(.command) ? .toggle : .single
        layoutCache.sync(with: deck)
        selection?.click(id, in: layoutCache.orderedIDs, mode: mode)
    }
}
