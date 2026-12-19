#if arch(arm64)
import Accelerate
import CryptoKit
import Foundation

/// 選択したRGBX画像だけを扱う。画像の座標は左上原点、整形時だけ左下原点に変換する。
enum RCBundledTextRecognizer {
    private struct Box {
        let left, top, right, bottom: Int
        var width: Int { right - left }
        var height: Int { bottom - top }
    }

    private struct Assets {
        let runtime: URL
        let directory: URL

        init() throws {
            guard let executable = Bundle.main.executableURL else { throw RCOCRError.workerFailed }
            let contents = executable.resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent()
            runtime = contents.appendingPathComponent("Frameworks/libonnxruntime.1.dylib")
            directory = contents.appendingPathComponent("Resources/RevclipOCR")
        }

        func bytes(_ file: String, hash: String) throws -> Data {
            let data = try Data(contentsOf: directory.appendingPathComponent(file), options: .mappedIfSafe)
            let actual = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            guard actual == hash else { throw RCOCRError.workerFailed }
            return data
        }

        func model(_ name: String, hash: String) throws -> RCOCRModel {
            guard let model = RCOCRModel(runtime: runtime, model: try bytes(name, hash: hash)) else {
                throw RCOCRError.workerFailed
            }
            return model
        }
    }

    /// 中心位置を合わせた双線形補間。元画像全体を浮動小数点に展開しない。
    private struct Sample {
        let low, high: Int
        let weight: Float

        init(_ index: Int, length: Int, target: Int, step: Int) {
            let position = max(0, (Float(index) + 0.5) * Float(length) / Float(target) - 0.5)
            let base = min(length - 1, Int(position))
            low = base * step
            high = min(length - 1, base + 1) * step
            weight = position - Float(base)
        }
    }

    private static func input(_ pixels: UnsafeBufferPointer<UInt8>, stride: Int, box: Box,
                              width: Int, height: Int, padded: Int, detection: Bool) -> [Float] {
        let plane = padded * height
        var data = [Float](repeating: 0, count: plane * 3)
        let xs = (0..<width).map { Sample($0, length: box.width, target: width, step: 4) }
        let factors: [Float] = detection ? [0.229, 0.224, 0.225] : [0.5, 0.5, 0.5]
        let means: [Float] = detection ? [0.485, 0.456, 0.406] : [0.5, 0.5, 0.5]
        for row in 0..<height {
            let y = Sample(row, length: box.height, target: height, step: stride)
            for channel in 0..<3 {
                let start = box.top * stride + box.left * 4 + (2 - channel)
                let a = start + y.low, b = start + y.high
                let output = channel * plane + row * padded
                for col in 0..<width {
                    let x = xs[col]
                    let top = Float(pixels[a + x.low]) * (1 - x.weight) + Float(pixels[a + x.high]) * x.weight
                    let bottom = Float(pixels[b + x.low]) * (1 - x.weight) + Float(pixels[b + x.high]) * x.weight
                    let value = (top * (1 - y.weight) + bottom * y.weight).rounded()
                    data[output + col] = (value / 255 - means[channel]) / factors[channel]
                }
            }
        }
        return data
    }

    /// 検出確率の高い隣接画素を一度ずつ訪問する。横書き用の矩形へまとめる。
    private static func regions(_ probabilities: UnsafeBufferPointer<Float>, width: Int, height: Int,
                                image: Box) throws -> [Box] {
        var mask = probabilities.map { $0 > 0.2 }
        var stack = [Int](), boxes = [Box]()
        let sx = Double(image.width) / Double(width), sy = Double(image.height) / Double(height)
        for seed in mask.indices where mask[seed] {
            mask[seed] = false
            stack.append(seed)
            var left = width, top = height, right = 0, bottom = 0
            var sum: Float = 0
            while let index = stack.popLast() {
                let x = index % width, y = index / width
                left = min(left, x); right = max(right, x)
                top = min(top, y); bottom = max(bottom, y)
                sum += probabilities[index]
                for yy in max(0, y - 1)...min(height - 1, y + 1) {
                    let base = yy * width
                    for next in (base + max(0, x - 1))...(base + min(width - 1, x + 1)) where mask[next] {
                        mask[next] = false
                        stack.append(next)
                    }
                }
            }
            let w = right - left, h = bottom - top
            guard min(w, h) >= 3, sum >= 0.45 * Float((w + 1) * (h + 1)) else { continue }
            let margin = Int((0.7 * Double(w * h) / Double(w + h)).rounded(.toNearestOrEven))
            let box = Box(left: max(0, Int((Double(left - margin) * sx).rounded(.toNearestOrEven))),
                          top: max(0, Int((Double(top - margin) * sy).rounded(.toNearestOrEven))),
                          right: min(image.width, Int((Double(right + margin) * sx).rounded(.toNearestOrEven))),
                          bottom: min(image.height, Int((Double(bottom + margin) * sy).rounded(.toNearestOrEven))))
            if min(box.width, box.height) > 3 {
                guard boxes.count < 128 else { throw RCOCRError.inputTooLarge }
                boxes.append(box)
            }
        }
        return joined(boxes, image: image)
    }

    /// 同じ行の隣接断片を一度に読む。日付と時刻の間にできる小さな重複枠もまとめる。
    private static func joined(_ boxes: [Box], image: Box) -> [Box] {
        var result = [Box](), merged = Set<Int>()
        for box in boxes.sorted(by: { $0.left < $1.left }) {
            if let index = result.lastIndex(where: { previous in
                let overlap = min(previous.bottom, box.bottom) - max(previous.top, box.top)
                let height = min(previous.height, box.height)
                return overlap * 4 >= height * 3 && box.left - previous.right <= height / 4
                    && max(previous.right, box.right) - previous.left <= height * 60
            }) {
                let prior = result[index]
                merged.insert(index)
                result[index] = Box(left: prior.left, top: min(prior.top, box.top),
                                    right: max(prior.right, box.right), bottom: max(prior.bottom, box.bottom))
            } else {
                result.append(box)
            }
        }
        for index in merged {
            let box = result[index]
            let extra = box.height / 6
            result[index] = Box(left: max(0, box.left - extra), top: box.top,
                                right: min(image.width, box.right + extra), bottom: box.bottom)
        }
        return result
    }

    private static func detect(_ pixels: UnsafeBufferPointer<UInt8>, image: Box, assets: Assets) throws -> [Box] {
        let model = try assets.model("tiny_det.onnx", hash: "193bab7a04fca699a6c82e6abb5b81bdb28177f0abd4062552b04908dafb19f8")
        let scale = min(960 / Double(max(image.width, image.height)), max(1, 64 / Double(min(image.width, image.height))))
        func dimension(_ n: Int) -> Int { max(32, 32 * Int((Double(n) * scale / 32).rounded(.toNearestOrEven))) }
        let width = dimension(image.width), height = dimension(image.height)
        var tensor = input(pixels, stride: image.width * 4, box: image, width: width, height: height,
                           padded: width, detection: true)
        var boxes: Result<[Box], Error>?
        let ok = tensor.withUnsafeMutableBufferPointer { data in
            model.run(data.baseAddress!, count: data.count, width: width, height: height, classes: 1) { values, count in
                boxes = Result { try regions(.init(start: values, count: count), width: width, height: height, image: image) }
            }
        }
        guard ok, let boxes else { throw RCOCRError.workerFailed }
        return try boxes.get()
    }

    /// 一文字程度の枠では細い隣接文字が検出から漏れることがある。隣の枠をまたがずに補う。
    private static func expanded(_ box: Box, boxes: [Box], image: Box) -> Box {
        guard Double(box.width) < 1.45 * Double(box.height) else { return box }
        let padding = Int((Double(box.height) * 0.6).rounded())
        var left = max(0, box.left - padding), right = min(image.width, box.right + padding)
        for other in boxes where other.bottom > box.top && other.top < box.bottom {
            if other.right <= box.left { left = max(left, other.right) }
            if other.left >= box.right { right = min(right, other.left) }
        }
        return Box(left: left, top: box.top, right: right, bottom: box.bottom)
    }

    private static func decode(_ values: UnsafePointer<Float>, count: Int, alphabet: [String]) -> (String, Float) {
        var text = "", last = 0, emitted = 0
        var sum: Float = 0
        for offset in stride(from: 0, to: count, by: alphabet.count) {
            var confidence: Float = 0, index: vDSP_Length = 0
            vDSP_maxvi(values + offset, 1, &confidence, &index, vDSP_Length(alphabet.count))
            let token = Int(index)
            // CTCの空白は同じ文字の連続を区切る。辞書の末尾にある本物の空白は残す。
            if token != 0, token != last, token < alphabet.count {
                text += alphabet[token]
                sum += confidence
                emitted += 1
            }
            last = token
        }
        return (text, sum / Float(max(1, emitted)))
    }

    static func recognize(_ data: Data, header: RCOCRWorkerProtocol.Header) throws -> RCOCRRecognition {
        guard data.count == header.byteCount else { throw RCOCRError.invalidSelection }
        let began = ProcessInfo.processInfo.systemUptime
        let assets = try Assets()
        let image = Box(left: 0, top: 0, right: header.width, bottom: header.height)
        let boxes = try data.withUnsafeBytes { bytes in
            try detect(bytes.bindMemory(to: UInt8.self), image: image, assets: assets)
        }
        guard !boxes.isEmpty else { throw RCOCRError.noText }
        let dictionary = try assets.bytes("characters.json", hash: "e6948b0b16c8d2c1255403b884fb9b3ecc3e5dea0ddafdfebe7276ef41520a08")
        let alphabet = try JSONDecoder().decode([String].self, from: dictionary)
        guard alphabet.count > 1, alphabet.first == "", alphabet.last == " " else { throw RCOCRError.workerFailed }
        let reader = try assets.model("small_rec.onnx", hash: "5435fd747c9e0efe15a96d0b378d5bd157e9492ed8fd80edf08f30d02fa24634")
        var lines = [RCOCRLine]()
        let w = Double(image.width), h = Double(image.height)
        var remaining = 64_000
        for box in boxes {
            let crop = expanded(box, boxes: boxes, image: image)
            let width = (48 * crop.width + crop.height - 1) / crop.height
            let padded = max(160, (width + 31) / 32 * 32)
            guard padded <= 3200, padded <= remaining else { throw RCOCRError.inputTooLarge }
            remaining -= padded
            var tensor = data.withUnsafeBytes { bytes in
                input(bytes.bindMemory(to: UInt8.self), stride: image.width * 4, box: crop, width: width,
                      height: 48, padded: padded, detection: false)
            }
            let ok = tensor.withUnsafeMutableBufferPointer { buffer in
                reader.run(buffer.baseAddress!, count: buffer.count, width: padded, height: 48, classes: alphabet.count) { values, count in
                    let (text, confidence) = decode(values, count: count, alphabet: alphabet)
                    guard confidence >= 0.5, !text.isEmpty else { return }
                    let rect = CGRect(x: Double(box.left) / w, y: 1 - Double(box.bottom) / h,
                                      width: Double(box.width) / w, height: Double(box.height) / h)
                    lines.append(.init(text: text, rect: rect, confidence: confidence))
                }
            }
            guard ok else { throw RCOCRError.workerFailed }
        }
        let text = RCVisionTextRecognizer.format(lines, imageSize: CGSize(width: w, height: h))
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw RCOCRError.noText }
        guard text.utf8.count <= 1024 * 1024 else { throw RCOCRError.inputTooLarge }
        return .init(text: text, lines: [], languages: ["ja", "en"], revision: 6,
                     seconds: ProcessInfo.processInfo.systemUptime - began)
    }
}
#endif
