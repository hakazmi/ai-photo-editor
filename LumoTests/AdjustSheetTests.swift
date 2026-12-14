import CoreImage
import UIKit
import XCTest
@testable import Lumo

/// Writes `screenshots/adjust-sheet.png`: every Adjust tool on original.jpg at −100 / 0 / +100 (bipolar) or
/// 0 / 50 / 100, labelled. Runs only with `TEST_RUNNER_LUMO_WRITE_SHEETS=1` (a review aid, not a check).
final class AdjustSheetTests: XCTestCase {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    }

    func testWriteAdjustSheet() throws {
        guard ProcessInfo.processInfo.environment["LUMO_WRITE_SHEETS"] == "1" else {
            throw XCTSkip("set TEST_RUNNER_LUMO_WRITE_SHEETS=1 to write the sheet")
        }
        let url = repoRoot.appendingPathComponent("local-filters/reference/original.jpg")
        let photo = try XCTUnwrap(FilterPhoto(url: url))
        let input = CIImage(cgImage: try XCTUnwrap(photo.image(maxSide: 900)))
        let engine = RenderEngine.shared

        func render(_ tool: AdjustTool, _ value: Int) throws -> UIImage {
            var state = EditState.original
            state[tool] = value
            let out = AdjustPipeline.apply(state, to: input)
            return UIImage(cgImage: try XCTUnwrap(engine.context.createCGImage(out, from: input.extent)))
        }

        let cellW: CGFloat = 300, cellH = (cellW * input.extent.height / input.extent.width).rounded()
        let labelW: CGFloat = 150, header: CGFloat = 36, gap: CGFloat = 6, rowLabel: CGFloat = 26
        let tools = AdjustTool.allCases
        let half = (tools.count + 1) / 2
        let groupW = labelW + 3 * (cellW + gap)
        let size = CGSize(width: 2 * groupW + 20, height: header + CGFloat(half) * (cellH + rowLabel + gap))

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let font = UIFont(name: "Geist-SemiBold", size: 20) ?? .systemFont(ofSize: 20, weight: .semibold)
        let small = UIFont(name: "Geist-Medium", size: 16) ?? .systemFont(ofSize: 16, weight: .medium)
        let white: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.white]
        let grey: [NSAttributedString.Key: Any] = [.font: small, .foregroundColor: UIColor(white: 0.75, alpha: 1)]

        var images: [AdjustTool: [UIImage]] = [:]
        for tool in tools {
            images[tool] = try values(for: tool).map { try render(tool, $0) }
        }

        let sheet = UIGraphicsImageRenderer(size: size, format: format).pngData { context in
            UIColor(white: 0.06, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            ("Adjust tools on original.jpg (900 px, Adjust pipeline only)" as NSString)
                .draw(at: CGPoint(x: 12, y: 6), withAttributes: white)
            for (index, tool) in tools.enumerated() {
                let column = index < half ? 0 : 1, row = index < half ? index : index - half
                let x0 = CGFloat(column) * (groupW + 20)
                let y0 = header + CGFloat(row) * (cellH + rowLabel + gap)
                (tool.title as NSString).draw(at: CGPoint(x: x0 + 12, y: y0 + rowLabel + cellH / 2 - 12), withAttributes: white)
                for (i, value) in values(for: tool).enumerated() {
                    let x = x0 + labelW + CGFloat(i) * (cellW + gap)
                    (AdjustTool.label(value) as NSString).draw(at: CGPoint(x: x + 4, y: y0 + 2), withAttributes: grey)
                    images[tool]?[i].draw(in: CGRect(x: x, y: y0 + rowLabel, width: cellW, height: cellH))
                }
            }
        }
        let out = repoRoot.appendingPathComponent("screenshots/adjust-sheet.png")
        try FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
        try sheet.write(to: out)

        // Full-resolution crops for halo / banding checks: Brilliance, Highlights, Sharpen and Grain at their maximum.
        for (tool, value) in [(AdjustTool.brilliance, 100), (.highlights, -100), (.sharpen, 100), (.grain, 100), (.vignette, 100)] {
            let data = try XCTUnwrap(try render(tool, value).pngData())
            try data.write(to: repoRoot.appendingPathComponent("screenshots/adjust-\(tool.rawValue)\(value).png"))
        }
        print("ADJUST_SHEET \(out.path)")
    }

    private func values(for tool: AdjustTool) -> [Int] {
        tool.isBipolar ? [-100, 0, 100] : [0, 50, 100]
    }
}
