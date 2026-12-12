import ABCore
import TerminalUI

extension ReaderBuilder {
    private static let headerRoles: Set<String> = ["columnheader", "rowheader"]
    private static let tableRoles: Set<String> = ["table", "grid", "treegrid"]
    /// A cell wider than this holds prose, not a datum.
    private static let layoutCellWidth = 60

    static func tableRows(in node: SnapshotNode) -> [SnapshotNode] {
        node.children.flatMap { $0.role.lowercased() == "row" ? [$0] : tableRows(in: $0) }
    }

    /// True for a table that lays out a page, such as a Hacker News comment tree, rather than holding data.
    /// A table with a header cell of its own is data. Without one, it is layout when it nests a table, when
    /// no row has more than one filled cell, or when a cell holds a long text.
    static func isLayoutTable(_ table: SnapshotNode) -> Bool {
        guard !ownsHeader(table) else { return false }
        if hasNestedTable(table) { return true }
        let rows = tableRows(in: table)
        if rows.allSatisfy({ filledCells(in: $0) <= 1 }) { return true }
        return rows.contains { row in
            row.children.contains { GraphemeWidth.width(of: inlineText($0)) > layoutCellWidth }
        }
    }

    private static func filledCells(in row: SnapshotNode) -> Int {
        row.children.count { !inlineText($0).isEmpty }
    }

    /// A header of this table. The headers of a table nested inside it belong to that table.
    private static func ownsHeader(_ node: SnapshotNode) -> Bool {
        node.children.contains { child in
            let role = child.role.lowercased()
            return headerRoles.contains(role) || (!tableRoles.contains(role) && ownsHeader(child))
        }
    }

    private static func hasNestedTable(_ node: SnapshotNode) -> Bool {
        node.children.contains { tableRoles.contains($0.role.lowercased()) || hasNestedTable($0) }
    }
}
