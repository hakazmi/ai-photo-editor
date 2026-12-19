import Foundation

/// Everything needed to render an edit; `RenderEngine` turns it into an image
/// (`BeautifyPipeline` for face geometry, then `FilterPipeline` for the filter, then `AdjustPipeline`).
struct EditState: Codable, Hashable, Sendable {
    var filterId: String?
    /// 0 = original, 1 = the full filter (LUT and effects).
    var intensity: Double = 1
    /// Adjust tool values; only non-zero values are stored (0 = no-op), so "all at 0" equals "no adjustments".
    private(set) var adjustments: [AdjustTool: Int] = [:]
    /// Beautify (face geometry), per face; empty = untouched.
    var beautify = BeautifyState()

    static let original = EditState(filterId: nil, intensity: 0)

    init(filterId: String?, intensity: Double, adjustments: [AdjustTool: Int] = [:]) {
        self.filterId = filterId
        self.intensity = intensity
        adjustments.forEach { self[$0.key] = $0.value }
    }

    /// A tool's value (0 when unset); setting clamps to the tool's range and removes zeros.
    subscript(tool: AdjustTool) -> Int {
        get { adjustments[tool] ?? 0 }
        set {
            let clamped = min(max(newValue, tool.range.lowerBound), tool.range.upperBound)
            adjustments[tool] = clamped == 0 ? nil : clamped
        }
    }

    var hasFilter: Bool { filterId != nil && intensity > 0 }
    var hasAdjustments: Bool { !adjustments.isEmpty }
    var hasBeautify: Bool { !beautify.isEmpty }
    /// Something differs from the original photo.
    var isEdited: Bool { hasFilter || hasAdjustments || hasBeautify }

    mutating func resetAdjustments() { adjustments = [:] }

    /// Tools whose value differs between two states (row order).
    func changedTools(comparedTo other: EditState) -> [AdjustTool] {
        AdjustTool.allCases.filter { self[$0] != other[$0] }
    }
}
