// Elevation from AWS Terrain Tiles (Terrarium PNGs). Shared by the app and the data builder
// (tools/build_trail_data/main.swift), so both compute climbing the same way.
import CoreGraphics
import Foundation
import ImageIO

struct LatLon: Codable { let lat: Double; let lon: Double }

/// Ground distance in meters (equirectangular; plenty accurate at trail scale).
func distance(_ a: LatLon, _ b: LatLon) -> Double {
    let r = 6_371_000.0
    let dLat = (b.lat - a.lat) * .pi / 180
    let dLon = (b.lon - a.lon) * .pi / 180 * cos((a.lat + b.lat) / 2 * .pi / 180)
    return r * sqrt(dLat * dLat + dLon * dLon)
}

/// Resample a polyline at a fixed spacing (meters).
func resample(_ pts: [LatLon], every step: Double) -> [LatLon] {
    guard pts.count > 1 else { return pts }
    var out = [pts[0]]
    var carry = 0.0
    for i in 1..<pts.count {
        let a = pts[i - 1], b = pts[i]
        let d = distance(a, b)
        guard d > 0 else { continue }
        var t = step - carry
        while t <= d {
            let f = t / d
            out.append(LatLon(lat: a.lat + (b.lat - a.lat) * f, lon: a.lon + (b.lon - a.lon) * f))
            t += step
        }
        carry = d - (t - step)
    }
    if let last = pts.last, distance(out.last!, last) > step * 0.3 { out.append(last) }
    return out
}

/// Terrarium elevation tiles at zoom 13 (≈15 m per pixel in Marin), cached on disk as
/// `<cacheDir>/terrarium/13/<x>_<y>.png` and downloaded when missing. Not thread-safe: use one queue.
final class ElevationSource {
    static let zoom = 13
    static let tileSize = 256
    let cacheDir: URL
    private var tiles: [String: [Float]] = [:]
    private var failed: Set<String> = []

    init(cacheDir: URL) { self.cacheDir = cacheDir }

    func tile(_ x: Int, _ y: Int) -> [Float]? {
        let key = "\(x)/\(y)"
        if let t = tiles[key] { return t }
        if failed.contains(key) { return nil }
        let file = cacheDir.appendingPathComponent("terrarium/\(Self.zoom)/\(x)_\(y).png")
        if !FileManager.default.fileExists(atPath: file.path) {
            let url = URL(string: "https://s3.amazonaws.com/elevation-tiles-prod/terrarium/\(Self.zoom)/\(x)/\(y).png")!
            guard let data = Self.download(url) else { failed.insert(key); return nil }
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
        guard let src = CGImageSourceCreateWithURL(file as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil),
              let raw = img.dataProvider?.data as Data? else { failed.insert(key); return nil }
        // Read raw pixel bytes directly so no color management alters the encoded heights.
        let n = Self.tileSize
        let bpp = img.bitsPerPixel / 8, bpr = img.bytesPerRow
        let alphaFirst = [.first, .premultipliedFirst, .noneSkipFirst].contains(img.alphaInfo)
        let off = alphaFirst ? 1 : 0
        var elev = [Float](repeating: 0, count: n * n)
        raw.withUnsafeBytes { (p: UnsafeRawBufferPointer) in
            for row in 0..<n {
                for col in 0..<n {
                    let i = row * bpr + col * bpp + off
                    let r = Float(p[i]), g = Float(p[i + 1]), b = Float(p[i + 2])
                    elev[row * n + col] = r * 256 + g + b / 256 - 32768
                }
            }
        }
        tiles[key] = elev
        return elev
    }

    /// Bilinear-interpolated elevation in meters.
    func elevation(lat: Double, lon: Double) -> Double? {
        let size = Self.tileSize
        let n = Double(1 << Self.zoom) * Double(size)
        let px = (lon + 180) / 360 * n
        let latRad = lat * .pi / 180
        let py = (1 - log(tan(latRad) + 1 / cos(latRad)) / .pi) / 2 * n
        func sample(_ gx: Int, _ gy: Int) -> Double? {
            guard let t = tile(gx / size, gy / size) else { return nil }
            return Double(t[(gy % size) * size + (gx % size)])
        }
        let x0 = Int(px - 0.5), y0 = Int(py - 0.5)
        let fx = px - 0.5 - Double(x0), fy = py - 0.5 - Double(y0)
        guard let a = sample(x0, y0), let b = sample(x0 + 1, y0),
              let c = sample(x0, y0 + 1), let d = sample(x0 + 1, y0 + 1) else { return nil }
        return (a * (1 - fx) + b * fx) * (1 - fy) + (c * (1 - fx) + d * fx) * fy
    }

    private static func download(_ url: URL) -> Data? {
        for _ in 0..<2 {
            var result: Data?
            let done = DispatchSemaphore(value: 0)
            var request = URLRequest(url: url)
            request.timeoutInterval = 30
            URLSession.shared.dataTask(with: request) { data, response, _ in
                if (response as? HTTPURLResponse)?.statusCode == 200 { result = data }
                done.signal()
            }.resume()
            done.wait()
            if let result { return result }
        }
        return nil
    }
}

/// Meters climbed and descended along a line, in the order its points are drawn. Heights are
/// sampled every 20 m; wiggles under 2 m are tile noise and don't count. Nil if elevation is missing.
func elevationChange(_ pts: [LatLon], elev: ElevationSource) -> (up: Double, down: Double)? {
    guard let first = pts.first, let last = pts.last else { return nil }
    var samples = resample(pts, every: 20)
    if samples.count < 2 { samples = [first, last] }
    var heights: [Double] = []
    for s in samples {
        guard let h = elev.elevation(lat: s.lat, lon: s.lon) else { return nil }
        heights.append(h)
    }
    var up = 0.0, down = 0.0, ref = heights[0]
    for h in heights.dropFirst() {
        if h - ref >= 2 { up += h - ref; ref = h } else if ref - h >= 2 { down += ref - h; ref = h }
    }
    // Whatever is left at the end still counts, so a short final climb isn't lost.
    let rest = heights.last! - ref
    if rest > 0 { up += rest } else { down -= rest }
    return (up, down)
}
