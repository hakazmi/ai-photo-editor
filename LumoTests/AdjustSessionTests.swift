import XCTest
@testable import Lumo

/// Adjust edit logic: values, shared undo with filters, reset (one step), focus after undo, edits detection.
@MainActor
final class AdjustSessionTests: XCTestCase {
    private let catalog = FilterCatalog.shared

    private func session() throws -> EditSession {
        let url = try XCTUnwrap(Bundle.main.urls(forResourcesWithExtension: "jpg", subdirectory: nil)?.first)
        return EditSession(photo: try XCTUnwrap(FilterPhoto(url: url)), catalog: catalog, renderPreviews: false)
    }

    func testValuesClampAndZeroIsUnset() {
        var s = EditState.original
        s[.exposure] = 250
        XCTAssertEqual(s[.exposure], 100)
        s[.grain] = -20
        XCTAssertEqual(s[.grain], 0, "0…100 tools don't go negative")
        s[.exposure] = 0
        XCTAssertFalse(s.hasAdjustments)
        XCTAssertEqual(s, EditState.original, "all at 0 equals no adjustments")
    }

    func testDragRecordsOneStepOnRelease() throws {
        let s = try session()
        s.setAdjustment(.exposure, 10)
        s.setAdjustment(.exposure, 25)
        s.setAdjustment(.exposure, 40)
        XCTAssertEqual(s.history.undoStack.count, 0, "nothing recorded while dragging")
        s.commit()
        XCTAssertEqual(s.history.undoStack.count, 1)
        s.commit()
        XCTAssertEqual(s.history.undoStack.count, 1, "no duplicate step")
        s.undo()
        XCTAssertEqual(s.state[.exposure], 0)
    }

    func testUndoRedoAcrossFilterAndAdjust() throws {
        let s = try session()
        let filter = catalog.filters[0]
        s.select(filter)
        s.setAdjustment(.contrast, -30)
        s.commit()
        s.setAdjustment(.warmth, 50)
        s.commit()
        XCTAssertEqual(s.state.filterId, filter.id, "selecting a filter keeps adjustments and vice versa")

        s.undo()
        XCTAssertEqual(s.state[.warmth], 0)
        XCTAssertEqual(s.state[.contrast], -30)
        XCTAssertEqual(s.selectedAdjustTool, .warmth, "undo of an adjustment selects that tool")
        XCTAssertEqual(s.adjustFocus?.tool, .warmth)
        s.undo()
        XCTAssertEqual(s.state[.contrast], 0)
        XCTAssertEqual(s.state.filterId, filter.id)
        let focusBefore = s.adjustFocus
        s.undo()
        XCTAssertNil(s.state.filterId)
        XCTAssertEqual(s.adjustFocus, focusBefore, "a filter step doesn't move the Adjust focus")

        s.redo()
        s.redo()
        XCTAssertEqual(s.state[.contrast], -30)
        XCTAssertEqual(s.adjustFocus?.tool, .contrast)
        s.redo()
        XCTAssertEqual(s.state[.warmth], 50)
        XCTAssertEqual(s.state.filterId, filter.id)
    }

    func testSelectingAFilterKeepsAdjustments() throws {
        let s = try session()
        s.applyAdjustments([.exposure: 20, .tint: -10])
        s.select(catalog.filters[1])
        XCTAssertEqual(s.state[.exposure], 20)
        XCTAssertEqual(s.state[.tint], -10)
    }

    func testResetAllIsOneUndoStep() throws {
        let s = try session()
        s.select(catalog.filters[0])
        for (tool, value) in [(AdjustTool.exposure, 30), (.grain, 40), (.tint, -20)] {
            s.setAdjustment(tool, value)
            s.commit()
        }
        let steps = s.history.undoStack.count
        s.resetAllAdjustments()
        XCTAssertFalse(s.state.hasAdjustments)
        XCTAssertNotNil(s.state.filterId, "Reset keeps the filter")
        XCTAssertEqual(s.history.undoStack.count, steps + 1, "one step")
        s.undo()
        XCTAssertEqual(s.state[.exposure], 30)
        XCTAssertEqual(s.state[.grain], 40)
        XCTAssertEqual(s.state[.tint], -20)
    }

    func testDoubleTapResetIsOneUndoStep() throws {
        let s = try session()
        s.setAdjustment(.vignette, 60)
        s.commit()
        s.resetAdjustment(.vignette)
        XCTAssertEqual(s.state[.vignette], 0)
        XCTAssertEqual(s.history.undoStack.count, 2)
        s.undo()
        XCTAssertEqual(s.state[.vignette], 60)
    }

    func testAdjustmentOnlyEditCountsAsEdit() throws {
        let s = try session()
        XCTAssertFalse(s.hasEdits)
        s.setAdjustment(.saturation, -15)
        XCTAssertTrue(s.hasEdits, "discard sheet + swipe-back block apply to adjustment-only edits")
        s.setAdjustment(.saturation, 0)
        XCTAssertFalse(s.hasEdits)
    }

    func testHistoryCapIsSharedAt30() throws {
        let s = try session()
        for i in 1...40 {
            s.setAdjustment(.exposure, i)
            s.commit()
        }
        XCTAssertEqual(s.history.undoStack.count, EditHistory.maxDepth)
    }

    func testDebugAdjustParsing() {
        XCTAssertEqual(AdjustTool.parse("exposure=40,contrast=-20,tint=10,grain=30"),
                       [.exposure: 40, .contrast: -20, .tint: 10, .grain: 30])
        XCTAssertEqual(AdjustTool.parse("blackpoint=200,grain=-5,bogus=3"), [.blackPoint: 100])
        XCTAssertEqual(AdjustTool.named("Black Point"), .blackPoint)
        XCTAssertEqual(AdjustTool.label(24), "+24")
        XCTAssertEqual(AdjustTool.label(-15), "\u{2212}15")
        XCTAssertEqual(AdjustTool.label(0), "0")
    }

    func testToolRowOrder() {
        XCTAssertEqual(AdjustTool.allCases.map(\.title), ["Grain", "Bloom", "Exposure", "Brightness", "Contrast", "Highlights",
                                                         "Shadows", "Brilliance", "Black Point", "Saturation", "Vibrance",
                                                         "Warmth", "Tint", "Sharpen", "Vignette"])
        XCTAssertEqual(AdjustTool.allCases.filter { !$0.isBipolar }, [.grain, .bloom, .sharpen, .vignette])
    }
}
