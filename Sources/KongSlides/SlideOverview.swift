import AppKit
import SwiftUI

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
    @State private var dropTargetID: UUID?
    @AppStorage("overviewCardWidth") private var cardWidth = 176.0
    @AppStorage("overviewGroupBySection") private var groupBySection = true

    private var showSections: Bool {
        groupBySection && deck.hasNamedSections
    }

    var body: some View {
        let selectedIDs = selection?.selected ?? []
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text("幻灯片总览").font(.headline)
                Text(selectedIDs.count > 1 ? "共 \(deck.slides.count) 页 · 已选 \(selectedIDs.count) 页" : "共 \(deck.slides.count) 页")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                if deck.hasNamedSections {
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
                            ForEach(deck.overviewSections()) { section in
                                sectionBlock(section)
                            }
                        }
                        .padding(4)
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: cardWidth), spacing: 12)], spacing: 12) {
                            ForEach(Array(deck.slides.enumerated()), id: \.element.id) { index, slide in
                                overviewCard(index: index, slide: slide)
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
    private func sectionBlock(_ section: SlideOverviewSection) -> some View {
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
                        overviewCard(index: entry.index, slide: entry.slide)
                    }
                }
            }
        }
    }

    private func overviewCard(index: Int, slide: Slide) -> some View {
        let isSelected = selection?.selected.contains(slide.id) == true
        let isCurrent = slide.id == current
        let isDropTarget = dropTargetID == slide.id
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
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .strokeBorder(
                                isDropTarget ? Color.orange : (isSelected ? Color.accentColor : Color.secondary.opacity(0.22)),
                                lineWidth: isDropTarget || isSelected ? 2 : 1
                            )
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
        .draggable(slide.id.uuidString)
        .dropDestination(for: String.self) { values, _ in
            dropTargetID = nil
            guard let value = values.first, let source = UUID(uuidString: value) else { return false }
            return performDrop(source: source, onto: slide.id, adoptSection: showSections)
        } isTargeted: { targeted in
            if targeted {
                dropTargetID = slide.id
            } else if dropTargetID == slide.id {
                dropTargetID = nil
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
        selection?.click(id, in: deck.slides.map(\.id), mode: mode)
    }
}
