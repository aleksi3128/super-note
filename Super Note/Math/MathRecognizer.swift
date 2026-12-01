import CoreGraphics
import CoreML
import Foundation

/// Lit une formule manuscrite et la rend en LaTeX, entièrement sur l'appareil.
///
/// Modèle Pix2Text-MFR 1.5 (architecture TrOCR, licence MIT, voir
/// LICENSES.txt) converti en Core ML : un encodeur (image 384 × 384 → états
/// cachés) et un décodeur (jetons déjà produits → probabilités du suivant),
/// appelé jeton par jeton (décodage glouton). Le décodeur a une fonction par
/// longueur de séquence fixe (32, 64, 128 ou 256 jetons, poids partagés) ;
/// la séquence est complétée par du remplissage : le décodeur est causal,
/// une position ne voit pas celles qui la suivent.
nonisolated final class MathRecognizer: @unchecked Sendable {
    static let shared = MathRecognizer()

    enum Failure: Error, LocalizedError {
        case modelMissing, unreadableOutput

        var errorDescription: String? {
            switch self {
            case .modelMissing: "Le modèle de reconnaissance des formules est introuvable."
            case .unreadableOutput: "La formule n'a pas pu être lue."
            }
        }
    }

    private static let side = 384
    private static let lengths = [32, 64, 128, 256]
    private static let (startToken, endToken) = (1, 2)
    /// <pad>, <s>, </s>, <unk>, <mask> : jamais écrits.
    private static let specialTokens: Set<Int> = [0, 1, 2, 3, 4]

    private let lock = NSLock()
    private var models: (encoder: MLModel, decoders: [Int: MLModel], vocabulary: [String])?

    /// Charge les modèles (une fois ; quelques centaines de millisecondes).
    private func loaded() throws -> (encoder: MLModel, decoders: [Int: MLModel], vocabulary: [String]) {
        lock.lock()
        defer { lock.unlock() }
        if let models { return models }
        let bundle = Bundle(for: MathRecognizer.self)
        guard let encoderURL = bundle.url(forResource: "MathEncoder", withExtension: "mlmodelc"),
              let decoderURL = bundle.url(forResource: "MathDecoder", withExtension: "mlmodelc"),
              let vocabularyURL = bundle.url(forResource: "MathVocabulary", withExtension: "json")
        else { throw Failure.modelMissing }
        let configuration = MLModelConfiguration()
        // Le simulateur n'a ni GPU (MPS) ni Neural Engine pour Core ML.
        #if targetEnvironment(simulator)
        configuration.computeUnits = .cpuOnly
        #else
        configuration.computeUnits = .all
        #endif
        let vocabulary = try JSONDecoder().decode([String].self, from: Data(contentsOf: vocabularyURL))
        var decoders: [Int: MLModel] = [:]
        for length in Self.lengths {
            let functionConfiguration = MLModelConfiguration()
            functionConfiguration.computeUnits = configuration.computeUnits
            functionConfiguration.functionName = "decoder_\(length)"
            decoders[length] = try MLModel(contentsOf: decoderURL, configuration: functionConfiguration)
        }
        let result = (try MLModel(contentsOf: encoderURL, configuration: configuration), decoders, vocabulary)
        models = result
        return result
    }

    /// Prépare les modèles en arrière-plan (le premier usage est ainsi immédiat).
    func warmUp() {
        Task.detached(priority: .utility) { _ = try? self.loaded() }
    }

    /// LaTeX de la formule dessinée en noir sur fond blanc dans `image`.
    func recognize(_ image: CGImage, maxTokens: Int = 255) throws -> String {
        let (encoder, decoders, vocabulary) = try loaded()
        let pixels = try Self.pixelValues(image)
        let encoded = try encoder.prediction(from: MLDictionaryFeatureProvider(dictionary: ["pixel_values": pixels]))
        guard let hidden = encoded.featureValue(for: "hidden")?.multiArrayValue else { throw Failure.unreadableOutput }

        var tokens = [Self.startToken]
        while tokens.count <= maxTokens {
            guard let length = Self.lengths.first(where: { $0 >= tokens.count }), let decoder = decoders[length] else { break }
            let ids = try MLMultiArray(shape: [1, NSNumber(value: length)], dataType: .int32)
            let pointer = ids.dataPointer.bindMemory(to: Int32.self, capacity: length)
            for i in 0..<length { pointer[i] = i < tokens.count ? Int32(tokens[i]) : 0 }
            let output = try decoder.prediction(from: MLDictionaryFeatureProvider(dictionary: [
                "input_ids": ids, "encoder_hidden_states": hidden,
            ]))
            guard let logits = output.featureValue(for: "logits")?.multiArrayValue else { throw Failure.unreadableOutput }
            let next = Self.argmax(logits, position: tokens.count - 1)
            if next == Self.endToken { break }
            tokens.append(next)
        }
        return Self.text(of: tokens, vocabulary: vocabulary)
    }

    // MARK: - Image

    /// Image redimensionnée en 384 × 384 (sans garder les proportions, comme à
    /// l'entraînement), canaux RVB normalisés : (valeur / 255 − 0,5) / 0,5.
    private static func pixelValues(_ image: CGImage) throws -> MLMultiArray {
        let side = Self.side
        var bytes = [UInt8](repeating: 255, count: side * side * 4)
        let drawn: Bool = bytes.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                          bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: side, height: side))
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { throw Failure.unreadableOutput }
        let array = try MLMultiArray(shape: [1, 3, NSNumber(value: side), NSNumber(value: side)], dataType: .float32)
        let pointer = array.dataPointer.bindMemory(to: Float.self, capacity: 3 * side * side)
        let plane = side * side
        for i in 0..<plane {
            for c in 0..<3 {
                pointer[c * plane + i] = (Float(bytes[i * 4 + c]) / 255 - 0.5) / 0.5
            }
        }
        return array
    }

    // MARK: - Jetons

    private static func argmax(_ logits: MLMultiArray, position: Int) -> Int {
        // logits : [1, longueur, vocabulaire].
        let vocabulary = logits.shape[2].intValue
        let stride = logits.strides[1].intValue, step = logits.strides[2].intValue
        var best = 0
        switch logits.dataType {
        case .float16:
            let pointer = logits.dataPointer.bindMemory(to: Float16.self, capacity: logits.count)
            var top = -Float.infinity
            for v in 0..<vocabulary {
                let value = Float(pointer[position * stride + v * step])
                if value > top { top = value; best = v }
            }
        default:
            let pointer = logits.dataPointer.bindMemory(to: Float.self, capacity: logits.count)
            var top = -Float.infinity
            for v in 0..<vocabulary {
                let value = pointer[position * stride + v * step]
                if value > top { top = value; best = v }
            }
        }
        return best
    }

    /// BPE au niveau des octets (GPT-2) : chaque caractère d'un jeton code un octet.
    static func text(of tokens: [Int], vocabulary: [String]) -> String {
        var bytes: [UInt8] = []
        for token in tokens where !specialTokens.contains(token) && vocabulary.indices.contains(token) {
            for scalar in vocabulary[token].unicodeScalars {
                if let byte = byteDecoder[scalar.value] { bytes.append(byte) }
            }
        }
        return String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)
    }

    /// Inverse de `bytes_to_unicode` de GPT-2.
    private static let byteDecoder: [UInt32: UInt8] = {
        var printable = Array(33...126) + Array(161...172) + Array(174...255)
        var codes = printable
        var extra = 0
        for b in 0...255 where !printable.contains(b) {
            printable.append(b)
            codes.append(256 + extra)
            extra += 1
        }
        var map: [UInt32: UInt8] = [:]
        for (b, c) in zip(printable, codes) { map[UInt32(c)] = UInt8(b) }
        return map
    }()
}
