import AppKit
import PDFKit
import SwiftUI

@MainActor
final class ClipRingUIState: ObservableObject {
    @Published var isRingVisible = false
    @Published var isPinnedOpen = false
    @Published var items: [ClipItem] = []
    @Published var selectedIndex: Int = 0
    @Published var markedIDs: [String] = []
    @Published var collections: [String] = []
    @Published var activeCollection: String? = nil
    @Published var tagFilter: ClipTag? = nil
    @Published var isSearchActive = false
    @Published var searchQuery: String = ""
    @Published var sideStage: SidePanelStage = .none
    @Published var transforms: [ClipTransform] = []
    @Published var transformIndex: Int = 0
    @Published var detailFields: [ClipDetailField] = []
    @Published var detailIndex: Int = 0
    @Published var markedDetailIndices: [Int] = []
    @Published var detailsAnalyzingAI = false
    @Published var similarItems: [ClipItem] = []
    @Published var similarIndex: Int = 0
    @Published var showHints = true
    @Published var showColorSwatches = true
    @Published var statusLine: String = ""
    @Published var referenceItems: [ClipItem] = []
    @Published var referenceIndex: Int = 0
    @Published var referenceCollapsed = false
    @Published var referenceAppAffinity = true

    var selectedItem: ClipItem? {
        guard selectedIndex >= 0 && selectedIndex < items.count else { return nil }
        return items[selectedIndex]
    }
}

private struct VisualEffectGlass: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    let cornerRadius: CGFloat

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = .behindWindow
        view.state = .active
        view.wantsLayer = true
        view.layer?.cornerRadius = cornerRadius
        view.layer?.masksToBounds = true
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.layer?.cornerRadius = cornerRadius
    }
}

private struct PanelGlassBackground: View {
    let material: NSVisualEffectView.Material
    let cornerRadius: CGFloat
    let staticRender: Bool

    var body: some View {
        if staticRender {
            RoundedRectangle(cornerRadius: cornerRadius)
                .fill(Color(red: 0.13, green: 0.15, blue: 0.18).opacity(0.96))
        } else {
            VisualEffectGlass(material: material, cornerRadius: cornerRadius)
        }
    }
}

struct ClipRingPopupView: View {
    @ObservedObject var state: ClipRingUIState
    let storage: ClipRingStorage
    var staticRender: Bool = false
    var onSelectItem: ((Int) -> Void)?
    var onCommit: (() -> Void)?
    var onDismiss: (() -> Void)?
    var onSelectCollection: ((String?) -> Void)?
    var onSelectTag: ((ClipTag?) -> Void)?
    var onSearchChange: ((String) -> Void)?

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            if state.isSearchActive {
                searchBar
            }
            if !state.collections.isEmpty {
                collectionStrip
            }
            tagChipStrip
            Divider().opacity(0.28)
            itemList
            if state.showHints {
                Divider().opacity(0.24)
                hintFooter
            }
        }
        .frame(width: 468)
        .background(PanelGlassBackground(material: .hudWindow, cornerRadius: 16, staticRender: staticRender))
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .shadow(color: .black.opacity(0.28), radius: 22, y: 10)
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: "doc.on.clipboard.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color(red: 0.20, green: 0.83, blue: 0.60))
                Text("Clip Ring")
                    .font(.system(size: 12, weight: .semibold))
            }
            if let col = state.activeCollection {
                Text(col)
                    .font(.system(size: 10, weight: .medium))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color(red: 0.20, green: 0.83, blue: 0.60).opacity(0.20), in: Capsule())
            }
            if !state.markedIDs.isEmpty {
                Text("\(state.markedIDs.count) marked")
                    .font(.system(size: 10, weight: .semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.22), in: Capsule())
            }
            Spacer()
            Text(state.statusLine.isEmpty ? (state.isPinnedOpen ? "Pinned open · ↵ paste · Esc close" : "Release ⌘ to paste") : state.statusLine)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            if state.isPinnedOpen {
                Button { onDismiss?() } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var searchBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Text(state.searchQuery.isEmpty ? "Type to filter ring…" : state.searchQuery)
                .font(.system(size: 12))
                .foregroundStyle(state.searchQuery.isEmpty ? .secondary : .primary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("Esc")
                .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 5)
                .padding(.vertical, 1.5)
                .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
        .padding(.horizontal, 12)
        .padding(.bottom, 6)
    }

    @ViewBuilder
    private var collectionStrip: some View {
        let strip = HStack(spacing: 5) {
            collectionChip(index: 1, title: "All", active: state.activeCollection == nil) {
                onSelectCollection?(nil)
            }
            ForEach(Array(state.collections.prefix(8).enumerated()), id: \.offset) { offset, name in
                collectionChip(index: offset + 2, title: name, active: state.activeCollection == name) {
                    onSelectCollection?(name)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 6)

        if staticRender {
            strip
        } else {
            ScrollView(.horizontal, showsIndicators: false) { strip }
        }
    }

    private func collectionChip(index: Int, title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text("\(index)")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundStyle(active ? .primary : .secondary)
                Text(title)
                    .font(.system(size: 10.5, weight: active ? .semibold : .regular))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(active ? Color(red: 0.20, green: 0.83, blue: 0.60).opacity(0.24) : Color.primary.opacity(0.06), in: Capsule())
            .overlay(Capsule().strokeBorder(active ? Color(red: 0.20, green: 0.83, blue: 0.60).opacity(0.65) : .clear, lineWidth: 0.8))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var tagChipStrip: some View {
        let tags: [ClipTag?] = [nil, .text, .code, .url, .color, .image, .pdf, .file, .group]
        let strip = HStack(spacing: 4) {
            ForEach(tags, id: \.self) { tag in
                let active = state.tagFilter == tag
                Button { onSelectTag?(tag) } label: {
                    Text(tag?.label ?? "All")
                        .font(.system(size: 10, weight: active ? .semibold : .regular))
                        .foregroundStyle(active ? .primary : .secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(active ? Color.primary.opacity(0.14) : Color.clear, in: Capsule())
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 6)

        if staticRender {
            strip
        } else {
            ScrollView(.horizontal, showsIndicators: false) { strip }
        }
    }

    @ViewBuilder
    private var itemList: some View {
        let rows = VStack(spacing: 3) {
            if state.items.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "tray")
                        .font(.system(size: 20))
                        .foregroundStyle(.secondary)
                    Text(state.isSearchActive ? "No matching clips" : "Clipboard ring is empty")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 36)
            } else {
                ForEach(Array(state.items.prefix(30).enumerated()), id: \.element.id) { idx, item in
                    ClipRingRowView(
                        item: item,
                        index: idx,
                        isSelected: idx == state.selectedIndex,
                        markOrder: state.markedIDs.firstIndex(of: item.id).map { $0 + 1 },
                        showColorSwatches: state.showColorSwatches,
                        storage: storage
                    )
                    .id(item.id)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        onSelectItem?(idx)
                        if state.isPinnedOpen { onCommit?() }
                    }
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)

        if staticRender {
            rows
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    rows
                }
                .frame(maxHeight: 330)
                .onChange(of: state.selectedIndex) { _, newIdx in
                    if newIdx >= 0 && newIdx < state.items.count {
                        withAnimation(.easeOut(duration: 0.12)) {
                            proxy.scrollTo(state.items[newIdx].id, anchor: .center)
                        }
                    }
                }
            }
        }
    }

    private var hintFooter: some View {
        HStack(spacing: 6) {
            hintCap("V", "Cycle")
            hintCap("␣", "Preview")
            hintCap("X", "Transform")
            hintCap("D", "Details")
            hintCap("P", "Pin")
            hintCap("G", "Group")
            hintCap("F", "Search")
            hintCap("B", "Back")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }

    private func hintCap(_ key: String, _ label: String) -> some View {
        HStack(spacing: 2.5) {
            Text(key)
                .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                .padding(.horizontal, 3.5)
                .padding(.vertical, 1.5)
                .background(Color.primary.opacity(0.11), in: RoundedRectangle(cornerRadius: 3.5))
            Text(label)
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .fixedSize(horizontal: true, vertical: false)
    }
}

private struct ClipRingRowView: View {
    let item: ClipItem
    let index: Int
    let isSelected: Bool
    let markOrder: Int?
    let showColorSwatches: Bool
    let storage: ClipRingStorage

    var body: some View {
        HStack(spacing: 9) {
            Text("\(index + 1)")
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(isSelected ? Color(red: 0.20, green: 0.83, blue: 0.60) : .secondary)
                .frame(width: 18, alignment: .trailing)

            badgeView

            VStack(alignment: .leading, spacing: 1.5) {
                Text(item.titlePreview)
                    .font(.system(size: 12, weight: isSelected ? .medium : .regular))
                    .lineLimit(1)
                HStack(spacing: 5) {
                    Text(item.primaryTag.label.uppercased())
                        .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(isSelected ? Color(red: 0.20, green: 0.83, blue: 0.60) : .secondary)
                    if let app = item.sourceAppName, !app.isEmpty {
                        Text("· \(app)")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if item.kind == .group {
                        Text("· \(item.groupChildren.count) items")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Spacer(minLength: 4)

            if let markOrder {
                Text("\(markOrder)")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white)
                    .frame(width: 18, height: 18)
                    .background(Color.accentColor, in: Circle())
            }
            if item.isPinned {
                Image(systemName: "pin.fill")
                    .font(.system(size: 9.5))
                    .foregroundStyle(Color.orange)
            }
            if isSelected {
                Image(systemName: "return")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6.5)
        .background(
            RoundedRectangle(cornerRadius: 9)
                .fill(isSelected ? Color(red: 0.20, green: 0.83, blue: 0.60).opacity(0.18) : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9)
                .strokeBorder(isSelected ? Color(red: 0.20, green: 0.83, blue: 0.60).opacity(0.55) : Color.clear, lineWidth: 0.9)
        )
    }

    @ViewBuilder
    private var badgeView: some View {
        if showColorSwatches, let hex = item.detectedColorHex, let rgb = ClipTransformRegistry.hexToRGB(hex) {
            RoundedRectangle(cornerRadius: 5)
                .fill(Color(red: rgb.r, green: rgb.g, blue: rgb.b))
                .frame(width: 22, height: 22)
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.white.opacity(0.35), lineWidth: 0.8))
        } else if item.kind == .image, let img = ClipTransformRegistry.loadNSImage(item, storage: storage) {
            Image(nsImage: img)
                .resizable()
                .scaledToFill()
                .frame(width: 24, height: 24)
                .clipShape(RoundedRectangle(cornerRadius: 5))
        } else {
            Image(systemName: item.primaryTag.symbolName)
                .font(.system(size: 12))
                .foregroundStyle(isSelected ? Color(red: 0.20, green: 0.83, blue: 0.60) : .secondary)
                .frame(width: 22, height: 22)
                .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 5))
        }
    }
}

struct ClipRingSidePanelView: View {
    @ObservedObject var state: ClipRingUIState
    let storage: ClipRingStorage
    var staticRender: Bool = false
    var onSelectTransform: ((Int) -> Void)?
    var onSelectDetail: ((Int) -> Void)?
    var onSelectSimilar: ((Int) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            sideHeader
            Divider().opacity(0.24)
            sideBody
        }
        .frame(width: 310)
        .background(PanelGlassBackground(material: .hudWindow, cornerRadius: 14, staticRender: staticRender))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.white.opacity(0.15), lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .shadow(color: .black.opacity(0.24), radius: 18, y: 8)
    }

    private var sideHeader: some View {
        HStack(spacing: 6) {
            switch state.sideStage {
            case .transform:
                Image(systemName: "wand.and.stars")
                    .foregroundStyle(Color(red: 0.20, green: 0.83, blue: 0.60))
                Text("Transforms (X)")
                    .font(.system(size: 11.5, weight: .semibold))
                Spacer()
                Text("X / ⇧X · release ⌘")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
            case .details:
                Image(systemName: "list.bullet.rectangle")
                    .foregroundStyle(Color(red: 0.20, green: 0.83, blue: 0.60))
                Text("Details (D)")
                    .font(.system(size: 11.5, weight: .semibold))
                Spacer()
                if state.detailsAnalyzingAI {
                    ProgressView().controlSize(.mini)
                } else {
                    Text("D / hold D marks")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                }
            case .similar:
                Image(systemName: "sparkle.magnifyingglass")
                    .foregroundStyle(Color(red: 0.20, green: 0.83, blue: 0.60))
                Text("Similar (R)")
                    .font(.system(size: 11.5, weight: .semibold))
                Spacer()
                Text("R to cycle")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
            case .preview:
                Image(systemName: "eye.fill")
                    .foregroundStyle(Color(red: 0.20, green: 0.83, blue: 0.60))
                Text("Preview (Space)")
                    .font(.system(size: 11.5, weight: .semibold))
                Spacer()
                Text("Space ×2 → Reference")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
            case .none:
                EmptyView()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    @ViewBuilder
    private var sideBody: some View {
        switch state.sideStage {
        case .transform:
            let content = VStack(spacing: 3) {
                if state.transforms.isEmpty {
                    Text("No transforms available for this item")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(18)
                } else {
                    ForEach(Array(state.transforms.prefix(8).enumerated()), id: \.offset) { idx, t in
                        let selected = idx == state.transformIndex
                        HStack(spacing: 8) {
                            Image(systemName: t.icon)
                                .font(.system(size: 11))
                                .frame(width: 18)
                                .foregroundStyle(selected ? Color(red: 0.20, green: 0.83, blue: 0.60) : .secondary)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(t.label).font(.system(size: 11.5, weight: selected ? .semibold : .regular))
                                Text(t.subtitle).font(.system(size: 9.5)).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(selected ? Color(red: 0.20, green: 0.83, blue: 0.60).opacity(0.18) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                        .onTapGesture { onSelectTransform?(idx) }
                    }
                }
            }
            .padding(7)

            if staticRender { content } else { ScrollView { content }.frame(maxHeight: 280) }

        case .details:
            let content = VStack(spacing: 3) {
                if state.detailFields.isEmpty {
                    Text(state.detailsAnalyzingAI ? "Analyzing with Friday AI…" : "No fields extracted yet")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(18)
                } else {
                    ForEach(Array(state.detailFields.prefix(8).enumerated()), id: \.offset) { idx, f in
                        let selected = idx == state.detailIndex
                        let marked = state.markedDetailIndices.contains(idx)
                        HStack(spacing: 8) {
                            Text(f.key)
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .frame(width: 86, alignment: .leading)
                                .lineLimit(1)
                            Text(f.value)
                                .font(.system(size: 11.5, weight: selected ? .semibold : .regular))
                                .lineLimit(2)
                            Spacer(minLength: 4)
                            if f.source == "ai" {
                                Text("AI")
                                    .font(.system(size: 8.5, weight: .bold))
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1)
                                    .background(Color.purple.opacity(0.22), in: Capsule())
                            }
                            if marked {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(selected ? Color(red: 0.20, green: 0.83, blue: 0.60).opacity(0.18) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                        .onTapGesture { onSelectDetail?(idx) }
                    }
                }
            }
            .padding(7)

            if staticRender { content } else { ScrollView { content }.frame(maxHeight: 280) }

        case .similar:
            let content = VStack(spacing: 3) {
                if state.similarItems.isEmpty {
                    Text("No similar items found")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(18)
                } else {
                    ForEach(Array(state.similarItems.enumerated()), id: \.element.id) { idx, sim in
                        let selected = idx == state.similarIndex
                        HStack(spacing: 8) {
                            Image(systemName: sim.primaryTag.symbolName)
                                .font(.system(size: 11))
                                .foregroundStyle(selected ? Color(red: 0.20, green: 0.83, blue: 0.60) : .secondary)
                            Text(sim.titlePreview)
                                .font(.system(size: 11.5, weight: selected ? .semibold : .regular))
                                .lineLimit(2)
                            Spacer()
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(selected ? Color(red: 0.20, green: 0.83, blue: 0.60).opacity(0.18) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                        .onTapGesture { onSelectSimilar?(idx) }
                    }
                }
            }
            .padding(7)

            if staticRender { content } else { ScrollView { content }.frame(maxHeight: 280) }

        case .preview:
            if let item = state.selectedItem {
                ClipContentPreviewCard(item: item, storage: storage, staticRender: staticRender)
                    .padding(12)
                    .frame(maxHeight: 300)
            }

        case .none:
            EmptyView()
        }
    }
}

struct ClipContentPreviewCard: View {
    let item: ClipItem
    let storage: ClipRingStorage
    var staticRender: Bool = false

    var body: some View {
        let card = VStack(alignment: .leading, spacing: 8) {
            if let hex = item.detectedColorHex, let rgb = ClipTransformRegistry.hexToRGB(hex) {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color(red: rgb.r, green: rgb.g, blue: rgb.b))
                    .frame(height: 84)
                    .overlay(
                        Text(hex)
                            .font(.system(size: 14, weight: .bold, design: .monospaced))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Color.black.opacity(0.45), in: Capsule())
                    )
            } else if item.kind == .image, let img = ClipTransformRegistry.loadNSImage(item, storage: storage) {
                Image(nsImage: img)
                    .resizable()
                    .scaledToFit()
                    .frame(maxHeight: 200)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                if let ocr = item.ocrText, !ocr.isEmpty {
                    Text(ocr)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            } else if item.kind == .group {
                ForEach(item.groupChildren) { child in
                    HStack(spacing: 6) {
                        Image(systemName: child.primaryTag.symbolName).font(.caption)
                        Text(child.titlePreview).font(.system(size: 11.5)).lineLimit(2)
                    }
                    .padding(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                }
            } else if let text = item.text, !text.isEmpty {
                Text(String(text.prefix(1800)))
                    .font(item.tags.contains(.code) || item.tags.contains(.json)
                        ? .system(size: 11, design: .monospaced)
                        : .system(size: 12))
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if !item.filePaths.isEmpty {
                ForEach(item.filePaths.prefix(8), id: \.self) { path in
                    HStack(spacing: 6) {
                        Image(systemName: "doc.fill").foregroundStyle(.secondary)
                        VStack(alignment: .leading) {
                            Text(URL(fileURLWithPath: path).lastPathComponent).font(.system(size: 12, weight: .medium))
                            Text(path).font(.system(size: 9.5)).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
            }
        }
        if staticRender { card } else { ScrollView { card } }
    }
}

struct ReferenceCarouselView: View {
    @ObservedObject var state: ClipRingUIState
    let storage: ClipRingStorage
    var staticRender: Bool = false
    var onCopyCurrent: (() -> Void)?
    var onCloseCurrent: (() -> Void)?
    var onCloseAll: (() -> Void)?
    var onToggleCollapse: (() -> Void)?
    var onStep: ((Int) -> Void)?

    var body: some View {
        if state.referenceCollapsed {
            Button { onToggleCollapse?() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(Color(red: 0.20, green: 0.83, blue: 0.60))
                    Text("Reference (\(state.referenceItems.count))")
                        .font(.system(size: 11, weight: .semibold))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(PanelGlassBackground(material: .hudWindow, cornerRadius: 12, staticRender: staticRender))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8))
            }
            .buttonStyle(.plain)
        } else {
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(Color(red: 0.20, green: 0.83, blue: 0.60))
                    Text("Reference")
                        .font(.system(size: 11.5, weight: .semibold))
                    if state.referenceItems.count > 1 {
                        HStack(spacing: 4) {
                            Button { onStep?(-1) } label: { Image(systemName: "chevron.left.circle.fill") }.buttonStyle(.plain)
                            Text("\(state.referenceIndex + 1)/\(state.referenceItems.count)")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.secondary)
                            Button { onStep?(1) } label: { Image(systemName: "chevron.right.circle.fill") }.buttonStyle(.plain)
                        }
                    }
                    Spacer()
                    Button { onCopyCurrent?() } label: { Image(systemName: "doc.on.doc") }.buttonStyle(.plain).help("Copy")
                    Button { onToggleCollapse?() } label: { Image(systemName: "minus.circle") }.buttonStyle(.plain).help("Minimize")
                    Button { onCloseCurrent?() } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).help("Close")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)

                Divider().opacity(0.24)

                if state.referenceIndex >= 0 && state.referenceIndex < state.referenceItems.count {
                    ClipContentPreviewCard(item: state.referenceItems[state.referenceIndex], storage: storage, staticRender: staticRender)
                        .padding(12)
                }
                Spacer(minLength: 0)
            }
            .frame(width: 340, height: 210)
            .background(PanelGlassBackground(material: .hudWindow, cornerRadius: 14, staticRender: staticRender))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.white.opacity(0.16), lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .shadow(color: .black.opacity(0.28), radius: 18, y: 8)
        }
    }
}

private final class FloatingNonActivatingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(rect: NSRect, movable: Bool) {
        super.init(
            contentRect: rect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovableByWindowBackground = movable
        hidesOnDeactivate = false
    }
}

@MainActor
final class ClipRingWindowManager {
    let state = ClipRingUIState()
    private let storage: ClipRingStorage
    private var ringPanel: FloatingNonActivatingPanel?
    private var sidePanel: FloatingNonActivatingPanel?
    private var referencePanel: FloatingNonActivatingPanel?
    private var toastPanel: FloatingNonActivatingPanel?
    private var toastDismissWork: DispatchWorkItem?
    private var outsideClickMonitor: Any?

    var onSelectItem: ((Int) -> Void)?
    var onCommit: (() -> Void)?
    var onDismiss: (() -> Void)?
    var onSelectCollection: ((String?) -> Void)?
    var onSelectTag: ((ClipTag?) -> Void)?
    var onSelectTransform: ((Int) -> Void)?
    var onSelectDetail: ((Int) -> Void)?
    var onSelectSimilar: ((Int) -> Void)?
    var onCopyReference: (() -> Void)?
    var onCloseReference: (() -> Void)?
    var onStepReference: ((Int) -> Void)?

    init(storage: ClipRingStorage) {
        self.storage = storage
    }

    func showRing() {
        ensureRingPanel()
        guard let panel = ringPanel else { return }
        positionNearCursor(panel: panel, width: 468, height: 420)
        panel.orderFrontRegardless()
        installOutsideClickMonitor()
        syncSidePanel()
    }

    func hideRing() {
        ringPanel?.orderOut(nil)
        sidePanel?.orderOut(nil)
        removeOutsideClickMonitor()
    }

    func syncSidePanel() {
        guard state.isRingVisible, state.sideStage != .none else {
            sidePanel?.orderOut(nil)
            return
        }
        ensureSidePanel()
        guard let ring = ringPanel, let side = sidePanel else { return }
        let ringFrame = ring.frame
        let screen = ring.screen ?? NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let sideWidth: CGFloat = 310
        let sideHeight: CGFloat = 340
        let gap: CGFloat = 10
        var x = ringFrame.maxX + gap
        if x + sideWidth > visible.maxX {
            x = max(visible.minX + 8, ringFrame.minX - sideWidth - gap)
        }
        let y = max(visible.minY + 12, min(visible.maxY - sideHeight - 12, ringFrame.maxY - sideHeight))
        side.setFrame(NSRect(x: x, y: y, width: sideWidth, height: sideHeight), display: true)
        side.orderFrontRegardless()
    }

    func syncReferencePanel() {
        guard !state.referenceItems.isEmpty else {
            referencePanel?.orderOut(nil)
            return
        }
        if referencePanel == nil {
            let panel = FloatingNonActivatingPanel(rect: NSRect(x: 0, y: 0, width: 340, height: 240), movable: true)
            let root = ReferenceCarouselView(
                state: state,
                storage: storage,
                onCopyCurrent: { [weak self] in self?.onCopyReference?() },
                onCloseCurrent: { [weak self] in self?.onCloseReference?() },
                onCloseAll: { [weak self] in
                    self?.state.referenceItems.removeAll()
                    self?.referencePanel?.orderOut(nil)
                },
                onToggleCollapse: { [weak self] in
                    guard let self else { return }
                    self.state.referenceCollapsed.toggle()
                    self.resizeReferencePanel()
                },
                onStep: { [weak self] delta in self?.onStepReference?(delta) }
            )
            panel.contentView = NSHostingView(rootView: root)
            if let screen = NSScreen.main ?? NSScreen.screens.first {
                let vf = screen.visibleFrame
                panel.setFrameOrigin(NSPoint(x: vf.maxX - 364, y: vf.maxY - 268))
            }
            referencePanel = panel
        }
        resizeReferencePanel()
        referencePanel?.orderFrontRegardless()
    }

    func showToast(_ message: String) {
        guard !message.isEmpty else { return }
        toastDismissWork?.cancel()
        if toastPanel == nil {
            toastPanel = FloatingNonActivatingPanel(rect: NSRect(x: 0, y: 0, width: 220, height: 34), movable: false)
        }
        guard let panel = toastPanel else { return }
        let pill = HStack(spacing: 6) {
            Image(systemName: "doc.on.clipboard.fill")
                .font(.system(size: 10.5))
                .foregroundStyle(Color(red: 0.20, green: 0.83, blue: 0.60))
            Text(message)
                .font(.system(size: 11.5, weight: .medium))
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(VisualEffectGlass(material: .hudWindow, cornerRadius: 12))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8))
        .clipShape(Capsule())

        let hosting = NSHostingView(rootView: pill)
        let size = hosting.fittingSize
        panel.contentView = hosting
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main
        let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let x = max(vf.minX + 12, min(vf.maxX - size.width - 12, mouse.x - size.width / 2))
        let y = max(vf.minY + 18, min(vf.maxY - size.height - 12, mouse.y + 18))
        panel.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
        panel.orderFrontRegardless()

        let work = DispatchWorkItem { [weak self] in
            self?.toastPanel?.orderOut(nil)
        }
        toastDismissWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.15, execute: work)
    }

    func teardown() {
        hideRing()
        referencePanel?.orderOut(nil)
        toastPanel?.orderOut(nil)
        ringPanel = nil
        sidePanel = nil
        referencePanel = nil
        toastPanel = nil
    }

    private func resizeReferencePanel() {
        guard let panel = referencePanel else { return }
        let size = state.referenceCollapsed ? NSSize(width: 144, height: 34) : NSSize(width: 340, height: 240)
        var frame = panel.frame
        let topY = frame.maxY
        frame.size = size
        frame.origin.y = topY - size.height
        panel.setFrame(frame, display: true)
    }

    private func ensureRingPanel() {
        guard ringPanel == nil else { return }
        let panel = FloatingNonActivatingPanel(rect: NSRect(x: 0, y: 0, width: 468, height: 420), movable: false)
        let root = ClipRingPopupView(
            state: state,
            storage: storage,
            onSelectItem: { [weak self] idx in self?.onSelectItem?(idx) },
            onCommit: { [weak self] in self?.onCommit?() },
            onDismiss: { [weak self] in self?.onDismiss?() },
            onSelectCollection: { [weak self] col in self?.onSelectCollection?(col) },
            onSelectTag: { [weak self] tag in self?.onSelectTag?(tag) }
        )
        panel.contentView = NSHostingView(rootView: root)
        ringPanel = panel
    }

    private func ensureSidePanel() {
        guard sidePanel == nil else { return }
        let panel = FloatingNonActivatingPanel(rect: NSRect(x: 0, y: 0, width: 310, height: 340), movable: false)
        let root = ClipRingSidePanelView(
            state: state,
            storage: storage,
            onSelectTransform: { [weak self] idx in self?.onSelectTransform?(idx) },
            onSelectDetail: { [weak self] idx in self?.onSelectDetail?(idx) },
            onSelectSimilar: { [weak self] idx in self?.onSelectSimilar?(idx) }
        )
        panel.contentView = NSHostingView(rootView: root)
        sidePanel = panel
    }

    private func positionNearCursor(panel: NSPanel, width: CGFloat, height: CGFloat) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main ?? NSScreen.screens.first
        let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let x = max(vf.minX + 16, min(vf.maxX - width - 16, mouse.x - width / 2))
        let y = max(vf.minY + 16, min(vf.maxY - height - 16, mouse.y - height / 2))
        panel.setFrame(NSRect(x: x, y: y, width: width, height: height), display: true)
    }

    private func installOutsideClickMonitor() {
        guard outsideClickMonitor == nil else { return }
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.state.isRingVisible else { return }
                let loc = NSEvent.mouseLocation
                let inRing = self.ringPanel?.frame.contains(loc) == true
                let inSide = self.sidePanel?.isVisible == true && self.sidePanel?.frame.contains(loc) == true
                if !inRing && !inSide {
                    self.onDismiss?()
                }
            }
        }
    }

    private func removeOutsideClickMonitor() {
        if let mon = outsideClickMonitor {
            NSEvent.removeMonitor(mon)
            outsideClickMonitor = nil
        }
    }
}

enum ClipRingPreviewRenderer {
    static func renderPreviewSheet(to url: URL, storage: ClipRingStorage) -> Bool {
        if Thread.isMainThread {
            return MainActor.assumeIsolated { renderOnMain(to: url, storage: storage) }
        }
        return DispatchQueue.main.sync {
            MainActor.assumeIsolated { renderOnMain(to: url, storage: storage) }
        }
    }

    @MainActor
    private static func renderOnMain(to url: URL, storage: ClipRingStorage) -> Bool {
        let state = ClipRingUIState()
            let now = Date().timeIntervalSince1970
            let sampleItems: [ClipItem] = [
                ClipItem(
                    id: "prev-1", timestamp: now, kind: .text,
                    text: "Invoice INV-2291 from Rendersoft LLC — Total: $1,240.00, Due Date: Sep 14, contact billing@rendersoft.io",
                    rtfBase64: nil, html: nil, blobFile: nil, filePaths: [], groupChildren: [],
                    primaryTag: .text, tags: [.text, .email], detectedColorHex: nil, isPinned: true,
                    collections: ["Work"], sourceAppName: "Mail", sourceBundleID: "com.apple.mail",
                    ocrText: nil, aiFields: nil, aiDescription: nil, pasteCount: 3, lastPastedAt: now, userNote: nil
                ),
                ClipItem(
                    id: "prev-2", timestamp: now - 40, kind: .text,
                    text: "func commitPaste() async throws { try await stageClipboard() }",
                    rtfBase64: nil, html: nil, blobFile: nil, filePaths: [], groupChildren: [],
                    primaryTag: .code, tags: [.code], detectedColorHex: nil, isPinned: false,
                    collections: ["Work"], sourceAppName: "Zed", sourceBundleID: "dev.zed.Zed",
                    ocrText: nil, aiFields: nil, aiDescription: nil, pasteCount: 1, lastPastedAt: nil, userNote: nil
                ),
                ClipItem(
                    id: "prev-3", timestamp: now - 90, kind: .text,
                    text: "#34D399",
                    rtfBase64: nil, html: nil, blobFile: nil, filePaths: [], groupChildren: [],
                    primaryTag: .color, tags: [.color], detectedColorHex: "#34D399", isPinned: false,
                    collections: [], sourceAppName: "Figma", sourceBundleID: "com.figma.Desktop",
                    ocrText: nil, aiFields: nil, aiDescription: nil, pasteCount: 0, lastPastedAt: nil, userNote: nil
                ),
                ClipItem(
                    id: "prev-4", timestamp: now - 150, kind: .text,
                    text: "https://friday.vastveit.dev/extensions",
                    rtfBase64: nil, html: nil, blobFile: nil, filePaths: [], groupChildren: [],
                    primaryTag: .url, tags: [.url], detectedColorHex: nil, isPinned: false,
                    collections: [], sourceAppName: "Safari", sourceBundleID: "com.apple.Safari",
                    ocrText: nil, aiFields: nil, aiDescription: nil, pasteCount: 2, lastPastedAt: nil, userNote: nil
                ),
            ]
            state.items = sampleItems
            state.selectedIndex = 0
            state.markedIDs = ["prev-2"]
            state.collections = ["Work", "Design"]
            state.activeCollection = nil
            state.sideStage = .details
            state.detailFields = ClipDetailsExtractor.extractInstant(from: sampleItems[0], storage: storage)
            state.detailIndex = 0
            state.referenceItems = [sampleItems[2]]
            state.referenceIndex = 0
            state.showHints = true
            state.showColorSwatches = true

            let transformState = ClipRingUIState()
            transformState.items = sampleItems
            transformState.selectedIndex = 2
            transformState.sideStage = .transform
            transformState.transforms = ClipTransformRegistry.transforms(
                for: sampleItems[2], storage: storage, collections: ["Work"], activeCollection: nil
            )
            transformState.transformIndex = 0

            let canvas = HStack(alignment: .top, spacing: 18) {
                ClipRingPopupView(state: state, storage: storage, staticRender: true)
                VStack(spacing: 14) {
                    ClipRingSidePanelView(state: state, storage: storage, staticRender: true)
                    ClipRingSidePanelView(state: transformState, storage: storage, staticRender: true)
                }
                ReferenceCarouselView(state: state, storage: storage, staticRender: true)
            }
            .padding(28)
            .background(
                LinearGradient(
                    colors: [Color(red: 0.08, green: 0.10, blue: 0.13), Color(red: 0.11, green: 0.15, blue: 0.18)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .environment(\.colorScheme, .dark)

            let renderer = ImageRenderer(content: canvas)
            renderer.scale = 2.0
            guard let cgImage = renderer.cgImage else { return false }
            let rep = NSBitmapImageRep(cgImage: cgImage)
            guard let png = rep.representation(using: .png, properties: [:]) else { return false }
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try png.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }
}
