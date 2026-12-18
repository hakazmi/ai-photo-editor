import XCTest
@testable import Lumo

/// Result zoom math: limits, anchored pinch, clamped pan (no empty edges), spring back below 1×, double-tap.
final class ZoomMathTests: XCTestCase {
    private let size = CGSize(width: 360, height: 480)

    func testClampKeepsTheCardCovered() {
        XCTAssertEqual(ZoomMath.clamp(CGSize(width: 50, height: -50), scale: 1, in: size), .zero, "1×: no pan")
        // 2×: the content is 720×960, so it may move ±180 / ±240.
        XCTAssertEqual(ZoomMath.clamp(CGSize(width: 500, height: -500), scale: 2, in: size), CGSize(width: 180, height: -240))
        XCTAssertEqual(ZoomMath.clamp(CGSize(width: 100, height: 30), scale: 2, in: size), CGSize(width: 100, height: 30))
    }

    func testPinchKeepsThePointUnderTheFingers() {
        let anchor = CGPoint(x: 90, y: -120)
        let state = ZoomMath.pinch(from: .identity, magnification: 2, anchor: anchor, in: size)
        XCTAssertEqual(state.scale, 2)
        // The content point under the fingers before (q = anchor at 1×) is still at the anchor: q·2 + offset = anchor.
        XCTAssertEqual(anchor.x * 2 + state.offset.width, anchor.x, accuracy: 0.001)
        XCTAssertEqual(anchor.y * 2 + state.offset.height, anchor.y, accuracy: 0.001)
        // Continuing from a zoomed state keeps the anchored point too.
        let more = ZoomMath.pinch(from: state, magnification: 1.5, anchor: anchor, in: size)
        let q = CGPoint(x: (anchor.x - state.offset.width) / state.scale, y: (anchor.y - state.offset.height) / state.scale)
        XCTAssertEqual(q.x * more.scale + more.offset.width, anchor.x, accuracy: 0.001)
    }

    func testScaleLimitsAndSpringBack() {
        XCTAssertEqual(ZoomMath.pinch(from: .identity, magnification: 20, anchor: .zero, in: size).scale, 5, "max 5×")
        let squeezed = ZoomMath.pinch(from: .identity, magnification: 0.3, anchor: .zero, in: size)
        XCTAssertEqual(squeezed.scale, ZoomMath.pinchFloor, "elastic below 1×")
        XCTAssertEqual(squeezed.offset, .zero)
        XCTAssertEqual(ZoomMath.settle(squeezed, in: size), .identity, "springs back to 1×")
        let zoomed = ZoomState(scale: 3, offset: CGSize(width: 9999, height: 0))
        XCTAssertEqual(ZoomMath.settle(zoomed, in: size), ZoomState(scale: 3, offset: CGSize(width: 360, height: 0)))
    }

    func testPanIsClamped() {
        let offset = ZoomMath.pan(from: CGSize(width: 100, height: 0), translation: CGSize(width: 400, height: -900),
                                  scale: 2, in: size)
        XCTAssertEqual(offset, CGSize(width: 180, height: -240))
    }

    func testDoubleTapTogglesAndCentresOnTheTap() {
        let tap = CGPoint(x: 60, y: 80)
        let zoomed = ZoomMath.doubleTap(.identity, at: tap, in: size)
        XCTAssertEqual(zoomed.scale, 2.5)
        XCTAssertEqual(tap.x * 2.5 + zoomed.offset.width, tap.x, accuracy: 0.001, "the tapped point stays put")
        XCTAssertEqual(ZoomMath.doubleTap(zoomed, at: tap, in: size), .identity, "second double-tap: back to 1×")
        let corner = ZoomMath.doubleTap(.identity, at: CGPoint(x: 180, y: 240), in: size)
        XCTAssertEqual(corner.offset, ZoomMath.clamp(corner.offset, scale: 2.5, in: size), "never past the edges")
    }

    func testCentredCoordinates() {
        XCTAssertEqual(ZoomMath.centred(CGPoint(x: 180, y: 240), in: size), .zero)
        XCTAssertEqual(ZoomMath.centred(.zero, in: size), CGPoint(x: -180, y: -240))
    }
}
