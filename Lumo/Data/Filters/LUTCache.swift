import CoreGraphics
import Foundation
import ImageIO

/// A 3D LUT ready for `CIColorCubeWithColorSpace`: `dimension`³ RGBA Float32, red fastest.
struct LUTCube: Sendable {
    let dimension: Int
    let data: Data
}

enum LUTError: Error, Equatable {
    case missingFile(String)
    case unreadable
    case wrongSize(width: Int, height: Int)
}

/// Loads LUT PNGs (8×8 tiles of 64×64: tile = blue, x = red, y = green) and keeps the
/// most recently used ~12 cubes (4 MB each) in memory.
final class LUTCache: @unchecked Sendable {
    static let shared = LUTCache()

    let capacity: Int
    private let bundle: Bundle
    private let lock = NSLock()
    private var cubes: [String: LUTCube] = [:]
    /// Least recently used first.
    private var order: [String] = []

    init(bundle: Bundle = .main, capacity: Int = 12) {
        self.bundle = bundle
        self.capacity = capacity
    }

    /// The cube for a bundled LUT file (e.g. `glow.png`); nil (and logged) if missing or malformed.
    func cube(named file: String) -> LUTCube? {
        if let cached = cached(file) { return cached }
        let name = (file as NSString).deletingPathExtension
        let ext = (file as NSString).pathExtension
        guard let url = bundle.url(forResource: name, withExtension: ext.isEmpty ? "png" : ext) else {
            print("LUTCache: missing \(file)")
            return nil
        }
        do {
            let cube = try Self.load(url: url)
            store(cube, for: file)
            return cube
        } catch {
            print("LUTCache: \(file) – \(error)")
            return nil
        }
    }

    var count: Int {
        lock.withLock { cubes.count }
    }

    /// Decodes a LUT PNG. Throws for files that aren't `(edge·8)²` pixels with edge 64 (or `dimension`).
    static func load(url: URL, dimension: Int = 64) throws -> LUTCube {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { throw LUTError.unreadable }
        return try cube(from: image, dimension: dimension)
    }

    static func cube(from image: CGImage, dimension: Int = 64) throws -> LUTCube {
        let tiles = Int(Double(dimension).squareRoot().rounded())
        let side = dimension * tiles
        guard tiles * tiles == dimension, image.width == side, image.height == side else {
            throw LUTError.wrongSize(width: image.width, height: image.height)
        }

        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { throw LUTError.unreadable }

        var floats = [Float](repeating: 1, count: dimension * dimension * dimension * 4)
        for b in 0..<dimension {
            let tileX = (b % tiles) * dimension
            let tileY = (b / tiles) * dimension
            for g in 0..<dimension {
                let row = (tileY + g) * side
                for r in 0..<dimension {
                    let p = (row + tileX + r) * 4
                    let q = ((b * dimension + g) * dimension + r) * 4
                    floats[q] = Float(pixels[p]) / 255
                    floats[q + 1] = Float(pixels[p + 1]) / 255
                    floats[q + 2] = Float(pixels[p + 2]) / 255
                }
            }
        }
        return LUTCube(dimension: dimension, data: floats.withUnsafeBufferPointer { Data(buffer: $0) })
    }

    // MARK: LRU

    private func cached(_ key: String) -> LUTCube? {
        lock.withLock {
            guard let cube = cubes[key] else { return nil }
            order.removeAll { $0 == key }
            order.append(key)
            return cube
        }
    }

    private func store(_ cube: LUTCube, for key: String) {
        lock.withLock {
            cubes[key] = cube
            order.removeAll { $0 == key }
            order.append(key)
            while order.count > capacity {
                cubes[order.removeFirst()] = nil
            }
        }
    }
}
