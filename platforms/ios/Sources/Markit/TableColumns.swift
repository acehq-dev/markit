#if canImport(UIKit)
import CoreGraphics

/// How wide a table's columns are.
public enum MarkitTableColumns: Equatable, Sendable {
    /// As wide as their text, up to `tableMaxColumnWidth`. The table scrolls
    /// sideways when that is wider than the row.
    case natural
    /// Narrowed until the table fits the row. A table of three or more columns
    /// that would get too narrow to read scrolls sideways instead.
    case fitted
}

/// Column widths of a `.fitted` table. Widths include the cell insets.
enum FittedColumns {
    /// Most of the row one column takes while others need room too.
    static let share: CGFloat = 0.6
    static let slack: CGFloat = 1.1
    static let widest: CGFloat = 280

    /// Widths of the columns in a row of `available`, and whether they fit it.
    /// `minimum` is asked for only when the table is wider than the row at its
    /// natural width: the widest piece of each column that cannot wrap.
    static func columns(natural: [CGFloat], available: CGFloat, textSize: CGFloat, minimum: () -> [CGFloat]) -> [CGFloat] {
        let natural = natural.map { ceil(max(0, $0)) }
        guard natural.reduce(0, +) > available else { return natural }
        let minimum = minimum()
        guard natural.count > 2 else { return widths(natural: natural, minimum: minimum, available: available) }
        let comfortable = natural.indices.map { column in
            ceil(min(natural[column], max(min(textSize * 13, widest), min(widest, minimum[column]))))
        }
        let readable = comfortable.map { ($0 / slack).rounded(.down) }
        guard readable.reduce(0, +) <= available else { return comfortable }
        return widths(natural: natural, minimum: readable, available: available)
    }

    /// Shares `available` among columns by their text: short columns keep their
    /// natural width, none drops below its minimum while others can give.
    static func widths(natural: [CGFloat], minimum: [CGFloat], available: CGFloat) -> [CGFloat] {
        guard natural.reduce(0, +) > available, available > 0 else { return natural }
        var minimum = natural.indices.map { min(natural[$0], ceil(max(0, minimum[$0]))) }
        let cap = natural.count > 1 ? (available * share).rounded(.down) : available
        if minimum.reduce(0, +) > available {
            let equal = (available / CGFloat(natural.count)).rounded(.down)
            minimum = minimum.map { min($0, equal) }
        }
        var widths = [CGFloat](repeating: 0, count: natural.count)
        var open = Array(natural.indices), room = available
        func settle(_ column: Int, _ width: CGFloat) {
            widths[column] = width
            room -= width
            open.removeAll { $0 == column }
        }
        while !open.isEmpty {
            let equal = room / CGFloat(open.count)
            let short = open.filter { natural[$0] <= equal }
            if short.isEmpty { break }
            for column in short { settle(column, natural[column]) }
        }
        while !open.isEmpty {
            let total = open.reduce(0) { $0 + natural[$1] }
            func shared(_ column: Int) -> CGFloat { room * natural[column] / total }
            if let column = open.first(where: { shared($0) < minimum[$0] }) { settle(column, minimum[column]); continue }
            if let column = open.first(where: { shared($0) > natural[$0] }) { settle(column, natural[column]); continue }
            if open.count > 1, let column = open.first(where: { shared($0) > cap }) { settle(column, cap); continue }
            let last = open.removeLast()
            var used: CGFloat = 0
            for column in open {
                widths[column] = shared(column).rounded(.down)
                used += widths[column]
            }
            widths[last] = room - used
            open = []
        }
        // Minimums can add up to more than the row: take it back where there is slack.
        var over = widths.reduce(0, +) - available
        while over > 0, let column = widths.indices.filter({ widths[$0] > minimum[$0] })
            .max(by: { widths[$0] - minimum[$0] < widths[$1] - minimum[$1] }) {
            let give = min(over, widths[column] - minimum[column])
            widths[column] -= give
            over -= give
        }
        return widths
    }
}
#endif
