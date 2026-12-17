import Foundation

/// The two sources of fixes, made one list.
enum SpanLocator {
    /// The model's fixes win: they come from a correction of the whole text
    /// and catch what the checker can't. A checker fix stands where the model
    /// changed nothing, and lends its reason to a model fix on the same words.
    static func merge(checker: [Fix], model: [Fix]) -> [Fix] {
        var out = model
        for fix in checker {
            if let i = out.firstIndex(where: { NSIntersectionRange($0.range, fix.range).length > 0 }) {
                if out[i].range == fix.range, out[i].replacement == fix.replacement, out[i].why.isEmpty {
                    out[i].why = fix.why
                    if out[i].rule.isEmpty { out[i].rule = fix.rule }
                }
                continue
            }
            out.append(fix)
        }
        return out.sorted { $0.range.location < $1.range.location }
    }
}
