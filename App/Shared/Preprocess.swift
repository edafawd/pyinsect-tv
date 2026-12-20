import CoreGraphics
import Foundation
import ImageIO

/// A decoded photo: 8-bit RGBA pixels, rows top to bottom, orientation already applied.
struct RGBAPhoto {
    let width: Int
    let height: Int
    let pixels: [UInt8]
}

enum PhotoError: LocalizedError {
    case unreadable

    var errorDescription: String? { "This photo could not be opened." }
}

/// Decodes a photo file (JPEG, HEIC, PNG...).
/// The model was trained on the file's raw colors, without color profiles applied, so the
/// photo is drawn in its own color space (no conversion), like the site and the Python executor.
/// - Parameters:
///   - data: The photo file.
///   - orientation: EXIF orientation (1-8). When nil, the file's own orientation is used.
func decodePhoto(_ data: Data, orientation: UInt32? = nil) throws -> RGBAPhoto {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
    else { throw PhotoError.unreadable }

    let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
    let fileOrientation = (properties?[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value
    let finalOrientation = orientation ?? fileOrientation ?? 1

    let width = image.width
    let height = image.height
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    let ownSpace = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }
    let spaces = [ownSpace, CGColorSpace(name: CGColorSpace.sRGB)].compactMap { $0 }

    var drawn = false
    for space in spaces where !drawn {
        pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ) else { return }
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            drawn = true
        }
    }
    guard drawn else { throw PhotoError.unreadable }
    return orient(RGBAPhoto(width: width, height: height, pixels: pixels), finalOrientation)
}

/// Turns the stored pixels upright, like Pillow's ImageOps.exif_transpose.
func orient(_ photo: RGBAPhoto, _ orientation: UInt32) -> RGBAPhoto {
    guard (2...8).contains(orientation) else { return photo }
    let w = photo.width, h = photo.height
    let swaps = orientation >= 5
    let outW = swaps ? h : w, outH = swaps ? w : h
    var out = [UInt8](repeating: 0, count: outW * outH * 4)
    photo.pixels.withUnsafeBufferPointer { src in
        out.withUnsafeMutableBufferPointer { dst in
            for y in 0..<outH {
                for x in 0..<outW {
                    let (sx, sy): (Int, Int)
                    switch orientation {
                    case 2: (sx, sy) = (w - 1 - x, y)
                    case 3: (sx, sy) = (w - 1 - x, h - 1 - y)
                    case 4: (sx, sy) = (x, h - 1 - y)
                    case 5: (sx, sy) = (y, x)
                    case 6: (sx, sy) = (y, h - 1 - x)
                    case 7: (sx, sy) = (w - 1 - y, h - 1 - x)
                    default: (sx, sy) = (w - 1 - y, x)  // 8
                    }
                    let s = (sy * w + sx) * 4, d = (y * outW + x) * 4
                    dst[d] = src[s]; dst[d + 1] = src[s + 1]; dst[d + 2] = src[s + 2]; dst[d + 3] = 255
                }
            }
        }
    }
    return RGBAPhoto(width: outW, height: outH, pixels: out)
}

// MARK: - Pillow-style resize

let inputSide = 224
private let resizedSide = 256
private let mean: [Double] = [0.485, 0.456, 0.406]
private let std: [Double] = [0.229, 0.224, 0.225]

private struct PixelWeights {
    let start: Int
    let weights: [Double]
}

/// Pillow's bilinear (antialiased) weights for the centered 224 output pixels of one axis.
private func resizeWeights(source: Int, resized: Int) -> [PixelWeights] {
    // Python's round() rounds halves to even.
    let offset = Int((Double(resized - inputSide) / 2).rounded(.toNearestOrEven))
    let scale = Double(source) / Double(resized)
    let support = max(scale, 1)
    return (0..<inputSide).map { index in
        let center = (Double(index + offset) + 0.5) * scale
        let start = max(Int(center - support + 0.5), 0)
        let end = min(Int(center + support + 0.5), source)
        let raw = (start..<end).map { i in max(0, 1 - abs((Double(i) - center + 0.5) / support)) }
        let total = raw.reduce(0, +)
        return PixelWeights(start: start, weights: raw.map { $0 / total })
    }
}

private func toByte(_ value: Double) -> UInt8 {
    UInt8(clamping: Int(value.rounded()))
}

/// Writes the classifier's input into `output` (3x224x224 floats, channels first):
/// shorter side to 256, center 224x224, ImageNet normalization. Same steps as training,
/// the site (preprocess.ts) and the Python executor.
func preprocess(_ photo: RGBAPhoto, into output: UnsafeMutablePointer<Float>) {
    let w = photo.width, h = photo.height
    let portrait = w < h
    let columns = resizeWeights(source: w, resized: portrait ? resizedSide : w * resizedSide / h)
    let rows = resizeWeights(source: h, resized: portrait ? h * resizedSide / w : resizedSide)

    let firstRow = rows[0].start
    let last = rows[inputSide - 1]
    let endRow = last.start + last.weights.count

    // Horizontal pass, rounded to bytes like Pillow.
    var narrowed = [UInt8](repeating: 0, count: (endRow - firstRow) * inputSide * 3)
    photo.pixels.withUnsafeBufferPointer { src in
        for y in firstRow..<endRow {
            for x in 0..<inputSide {
                let column = columns[x]
                let target = ((y - firstRow) * inputSide + x) * 3
                for channel in 0..<3 {
                    var value = 0.0
                    for (i, weight) in column.weights.enumerated() {
                        value += Double(src[(y * w + column.start + i) * 4 + channel]) * weight
                    }
                    narrowed[target + channel] = toByte(value)
                }
            }
        }
    }

    // Vertical pass and normalization.
    let plane = inputSide * inputSide
    for y in 0..<inputSide {
        let row = rows[y]
        for x in 0..<inputSide {
            for channel in 0..<3 {
                var value = 0.0
                for (i, weight) in row.weights.enumerated() {
                    value += Double(narrowed[((row.start - firstRow + i) * inputSide + x) * 3 + channel]) * weight
                }
                let byte = Double(toByte(value))
                output[channel * plane + y * inputSide + x] = Float((byte / 255 - mean[channel]) / std[channel])
            }
        }
    }
}
