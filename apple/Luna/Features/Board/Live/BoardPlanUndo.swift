import Foundation

/// What a kept plan changed (Plan my day, the estimates): its cards as they
/// were, and the focus blocks Keep added.
struct BoardPlanUndo {
    /// What it changed on a card.
    struct Was { let day: String?; let start: Int?; let estimate: Int?; let labels: [String] }

    var tasks: [UUID: Was] = [:]
    var focusBlocks: [UUID] = []
    var isEmpty: Bool { tasks.isEmpty && focusBlocks.isEmpty }

    /// The one Undo: the cards put back as they were, the blocks it kept taken out.
    nonisolated func undo(in b: inout Board) {
        for (id, was) in tasks {
            if let i = b.tasks.firstIndex(where: { $0.id == id }) {
                b.tasks[i].day = was.day
                b.tasks[i].startMinute = was.start; b.tasks[i].estimateMinutes = was.estimate; b.tasks[i].labels = was.labels
            }
        }
        let blocks = Set(focusBlocks)
        b.focusBlocks.removeAll { blocks.contains($0.id) }
    }
}
