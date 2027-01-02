import Metal
import XCTest
@testable import Veyra

/// The slideshow's rules are tested in prism/tests.
final class VisualizerTests: XCTestCase {
    /// Catches a shader that doesn't build into the app, and a Swift/Metal
    /// mismatch in the uniforms.
    @MainActor
    func testRendererStarts() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no GPU here") }
        XCTAssertNoThrow(try VisualizerRenderer.Pipelines(device: device))
        XCTAssertEqual(MemoryLayout<VisualizerUniforms>.size, 21 * MemoryLayout<Float>.size)
    }

    @MainActor
    func testSongMatchesTakeTurnsWithRandomPhotos() {
        XCTAssertEqual(PhotoSource.mixed(["m1", "m2", "r1"], ["r1", "r2", "r3", "r4"]), ["m1", "r2", "m2", "r3", "r1", "r4"])
        XCTAssertEqual(PhotoSource.mixed([], ["r1"]), ["r1"])
    }
}
