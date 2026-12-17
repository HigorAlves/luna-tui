import Foundation

/// RFC 7396, the JSON merge patch the machine's settings PATCHes take: an object's keys are merged one
/// by one, anything else (an array included) replaces what was there whole, and a null takes the key
/// away. Pure.
///
/// A key whose value is JSON null can't be set this way: null always removes. The settings write none.
public enum MergePatch {
    /// What turns `base` into `target`: only the keys that differ, a key gone as null. Past `depth`
    /// levels an object that changed goes whole (1: each top-level key is replaced whole), for an area
    /// whose machine merges only its top level.
    public static func diff(from base: [String: WireValue], to target: [String: WireValue], depth: Int = .max) -> [String: WireValue] {
        var patch: [String: WireValue] = [:]
        for (key, was) in base where target[key] == nil { patch[key] = .null }
        for (key, now) in target {
            let was = base[key]
            guard was != now else { continue }
            if depth > 1, case .object(let a)? = was, case .object(let b) = now {
                let inner = diff(from: a, to: b, depth: depth - 1)
                if !inner.isEmpty { patch[key] = .object(inner) }
            } else {
                patch[key] = now
            }
        }
        return patch
    }
}
