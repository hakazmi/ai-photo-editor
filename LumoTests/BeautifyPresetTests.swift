import CoreGraphics
import XCTest
@testable import Lumo

/// Beautify presets (one table, Custom, None, per face) and the landmark self-check (`LandmarkCheck`).
final class BeautifyPresetTests: XCTestCase {
    // MARK: Presets

    func testPresetTableMatchesTheSpec() {
        XCTAssertEqual(BeautifyPreset.natural.values.filter { $0.value != 0 }, [.leftEye: 15, .rightEye: 15, .faceWidth: 15, .noseWidth: 10,
                                                                                .smooth: 20, .eyeBags: 20])
        XCTAssertEqual(BeautifyPreset.glam.values.filter { $0.value != 0 }, [.leftEye: 25, .rightEye: 25, .vShape: 25, .noseSize: 15, .lipsPlump: 20,
                                                                             .smooth: 35, .eyeBags: 30, .eyeBright: 25])
        XCTAssertEqual(BeautifyPreset.cute.values.filter { $0.value != 0 }, [.leftEye: 35, .rightEye: 35, .chin: -20, .faceWidth: 20, .noseSize: 15,
                                                                             .smooth: 30, .eyeBags: 25, .eyeBright: 20])
        XCTAssertEqual(BeautifyPreset.slim.values.filter { $0.value != 0 }, [.faceWidth: 40, .vShape: 30, .jawline: 25, .smooth: 15])
        XCTAssertTrue(BeautifyPreset.none.values.allSatisfy { $0.value == 0 })
    }

    func testPresetSetsSlidersThenCustomThenNoneResets() {
        var face = BeautifyState.Face()
        XCTAssertEqual(face.preset, BeautifyPreset.none)
        face.apply(.glam)
        XCTAssertEqual(face.preset, .glam)
        XCTAssertEqual(face[.vShape], 25)
        XCTAssertEqual(face.eyeSize(.both), 25)
        face[.chin] = 5
        XCTAssertNil(face.preset, "a slider change after a preset = Custom")
        face.apply(.slim)
        XCTAssertEqual(face.preset, .slim)
        XCTAssertEqual(face[.chin], 0, "a preset replaces every slider")
        face.apply(.none)
        XCTAssertTrue(face.isEmpty)
        XCTAssertEqual(face.preset, BeautifyPreset.none)
        // Per face: face 2's preset leaves face 1 alone.
        var state = BeautifyState()
        state[face: 1].apply(.cute)
        XCTAssertEqual(state[face: 0].preset, BeautifyPreset.none)
        XCTAssertEqual(state[face: 1].preset, .cute)
    }

    // MARK: Landmark check

    func testLandmarkCheckPassesRealAndTiltedFaces() throws {
        for name in ["glam-shot", "golden-hour"] {
            let (face, size) = try BeautifyStage2Tests.fixture(name)
            XCTAssertEqual(LandmarkCheck.failures(face, size: size), [], name)
            XCTAssertEqual(LandmarkCheck.failures(BeautifyStage2Tests.rotated(face, by: 0.4, size: size), size: size), [], "\(name) tilted")
        }
    }

    func testLandmarkCheckCatchesBrokenPoints() throws {
        let (face, size) = try BeautifyStage2Tests.fixture("glam-shot")
        var stacked = face   // the simulator's failure: both eyes on one spot
        stacked.rightEye = face.leftEye
        stacked.rightPupil = face.leftPupil
        XCTAssertTrue(LandmarkCheck.failures(stacked, size: size).contains(.eyesApart))
        var noseUp = face
        noseUp.nose = face.nose.map { CGPoint(x: $0.x, y: $0.y + 0.2) }
        XCTAssertTrue(LandmarkCheck.failures(noseUp, size: size).contains(.noseBetweenEyesAndMouth))
        var mouthUp = face
        mouthUp.outerLips = face.outerLips.map { CGPoint(x: $0.x, y: $0.y + 0.15) }
        XCTAssertTrue(LandmarkCheck.failures(mouthUp, size: size).contains(.mouthBelowNose))
        var eyesOut = face
        eyesOut.leftEye = face.leftEye.map { CGPoint(x: $0.x - 0.5, y: $0.y) }
        eyesOut.leftPupil = nil
        XCTAssertTrue(LandmarkCheck.failures(eyesOut, size: size).contains(.eyesInsideFace))
        var jawUp = face
        jawUp.faceContour = face.faceContour.map { CGPoint(x: $0.x, y: $0.y + 0.3) }
        XCTAssertTrue(LandmarkCheck.failures(jawUp, size: size).contains(.jawAroundLowerFace))
        var missing = face
        missing.faceContour = []
        XCTAssertEqual(LandmarkCheck.failures(missing, size: size), [.missingPoints])
        XCTAssertEqual(Set(LandmarkCheck.run([face, stacked], size: size).keys), [1])
    }
}
