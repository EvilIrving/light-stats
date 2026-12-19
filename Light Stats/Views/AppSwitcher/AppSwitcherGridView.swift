//
//  AppSwitcherGridView.swift
//  Light Stats
//

import AppKit
import SwiftUI

/// Full-window grid panel: centered rows of live window tiles ordered by cross-application recency.
struct AppSwitcherGridView: View {

    let state: AppSwitcherPanelState
    var onHover: (Int) -> Void = { _ in }
    var onChoose: (Int) -> Void = { _ in }

    @State private var pointerSelectedID: String?

    private static let cornerRadius: CGFloat = 22

    private var selectedWindowID: String? {
        state.windows.indices.contains(state.selectedIndex)
            ? state.windows[state.selectedIndex].id
            : nil
    }

    var body: some View {
        let metrics = state.metrics
        let rows = AppSwitcherGridLayout.rowRanges(
            windowCount: state.windows.count,
            columns: metrics.columns
        )
        ScrollViewReader { reader in
            ScrollView(.vertical) {
                VStack(alignment: .center, spacing: AppSwitcherGridLayout.spacing) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, range in
                        HStack(alignment: .top, spacing: AppSwitcherGridLayout.spacing) {
                            ForEach(range, id: \.self) { index in
                                if state.windows.indices.contains(index) {
                                    tile(for: state.windows[index], index: index, tileSize: metrics.tileSize)
                                }
                            }
                        }
                    }
                }
                .frame(width: metrics.contentWidth, alignment: .center)
                .padding(AppSwitcherGridLayout.padding)
            }
            .scrollIndicators(metrics.isScrollable ? .automatic : .never)
            .onChange(of: selectedWindowID, initial: true) { _, id in
                guard metrics.isScrollable, let id, id != pointerSelectedID else { return }
                withAnimation(.easeOut(duration: 0.10)) {
                    reader.scrollTo(id, anchor: .center)
                }
            }
            .modifier(AppSwitcherPanelMaterial(cornerRadius: Self.cornerRadius))
            .frame(width: metrics.panelSize.width, height: metrics.panelSize.height)
        }
        .focusable(false)
    }

    private func tile(for item: WindowPreviewItem, index: Int, tileSize: CGSize) -> some View {
        WindowPreviewCard(
            item: item,
            size: tileSize,
            isSelected: index == state.selectedIndex,
            showsAppName: true,
            thumbnailService: state.thumbnailService
        )
        .id(item.id)
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onHover { inside in
            guard inside else { return }
            pointerSelectedID = item.id
            onHover(index)
        }
        .onTapGesture { onChoose(index) }
    }
}
