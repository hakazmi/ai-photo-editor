#if DEBUG
import PhotosUI
import SwiftUI

/// DEBUG bench for the filter engine (`-screen filterLab`): a photo with the selected filter (name pill,
/// HOLD to compare), intensity slider, category row, filter strip with live thumbnails, timings and an export test.
///
/// Flags: `-mockPhoto` (default anyway: a SampleLooks BEFORE photo; `-look`/`-gender` pick it), `-filter <id>`,
/// `-labLarge` (4032×5376 test photo), `-autoExport` (runs "Export test" on open), `-holdCompare` (HOLD forced on).
struct FilterLabView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var model = FilterLabModel()
    @State private var isHolding = false
    @State private var pickerItem: PhotosPickerItem?

    private let forceHold = DebugLaunch.flag("holdCompare")

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 10) {
                    header
                    previewArea
                    HStack(spacing: 14) {
                        IntensitySlider(
                            value: model.intensity,
                            defaultValue: model.selectedFilter?.defaultIntensity ?? 0,
                            onChange: model.setIntensity,
                            onReset: model.resetIntensity
                        )
                        .disabled(model.selectedFilter == nil)
                        .opacity(model.selectedFilter == nil ? 0.4 : 1)
                        HoldCompareButton(isHolding: $isHolding, forced: forceHold)
                    }
                    .padding(.leading, LumoSpacing.textMargin)
                    .padding(.trailing, LumoSpacing.cardMargin)
                    .padding(.top, 6)
                    LabCategoryRow(categories: model.catalog.categories, selected: model.category, onSelect: model.selectCategory)
                    LabFilterStrip(filters: model.filtersInCategory, selectedId: model.filterId,
                                   thumbnails: model.thumbnails, original: model.original, onSelect: model.select)
                    readout.id("readout")
                }
                .padding(.bottom, 24)
            }
            .onChange(of: model.exportText) {
                // -autoExport: bring the timings into view once the export finishes.
                if DebugLaunch.flag("autoExport") { withAnimation { proxy.scrollTo("readout", anchor: .bottom) } }
            }
        }
        .scrollIndicators(.hidden)
        .background(LumoColor.background.ignoresSafeArea())
        .foregroundStyle(LumoColor.textPrimary)
        .task { await model.loadInitialPhoto() }
        .onChange(of: pickerItem) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self) { await model.usePicked(data: data) }
            }
        }
    }

    private var showsOriginal: Bool { isHolding || forceHold }

    // MARK: Pieces

    private var header: some View {
        HStack(spacing: 10) {
            GlassIconButton(systemImage: "xmark", accessibilityLabel: "Close") { dismiss() }
            Text("Filter Lab").lumoStyle(.headline)
            Spacer()
            PhotosPicker(selection: $pickerItem, matching: .images) {
                GlassButtonLabel(title: "Pick photo", systemImage: "photo", fullWidth: false)
            }
            .accessibilityIdentifier("filterLab.pickPhoto")
        }
        .padding(.horizontal, LumoSpacing.cardMargin)
    }

    private var previewArea: some View {
        Color.clear
            .frame(height: 360)
            .overlay {
                if let image = showsOriginal ? model.original : (model.preview ?? model.original) {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .scaledToFit()
                } else {
                    ProgressView()
                }
            }
            .accessibilityIdentifier("filterLab.preview")
    }

    private var readout: some View {
        let t = model.timings
        return VStack(alignment: .leading, spacing: 4) {
            line("Photo", model.photoLabel)
            line("Filter", model.selectedFilter.map {
                "\($0.name) · \($0.categories.joined(separator: ", ")) · \(Int((model.intensity * 100).rounded()))% (default \(Int(($0.defaultIntensity * 100).rounded())))"
            } ?? "None")
            line("Preview", ms(t.previewMs) + " @ ≤\(Int(RenderEngine.previewSide))px")
            line("Thumbnails", ms(t.thumbnailBatchMs) + " for \(t.thumbnailCount)")
            line("Export", model.exportText)
            GlassButton(title: model.isExporting ? "Exporting…" : "Export test", systemImage: "square.and.arrow.down") {
                Task { await model.exportTest() }
            }
            .disabled(model.photo == nil || model.isExporting)
            .padding(.top, 8)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassBackground(cornerRadius: LumoRadius.card)
        .padding(.horizontal, LumoSpacing.cardMargin)
        .accessibilityIdentifier("filterLab.readout")
    }

    private func line(_ title: String, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(title).lumoStyle(.caption).foregroundStyle(LumoColor.textTertiary).frame(width: 78, alignment: .leading)
            Text(value).lumoStyle(.caption).monospacedDigit()
        }
    }

    private func ms(_ value: Double?) -> String {
        value.map { String(format: "%.0f ms", $0) } ?? "–"
    }
}

#Preview { FilterLabView() }
#endif
