/// The descriptors of the hover, select, drag, and scroll commands: the closing family of the
/// `CommandCatalog` ring. A method that no family names comes back to the first one.
extension CommandCatalog {
    static func advancedActionDescriptor(for method: RPCMethod) -> CommandDescriptor {
        switch method {
        case .pageHover: pageHoverDescriptor
        case .pageSelect: pageSelectDescriptor
        case .pageDrag: pageDragDescriptor
        case .pageScroll: pageScrollDescriptor
        default: daemonDescriptor(for: method)
        }
    }

    private static let pageHoverDescriptor = CommandDescriptor(
        method: .pageHover, summary: "Move the pointer over an element.", isMutating: true,
        parameters: [
            sessionParameter,
            tabParameter,
            targetParameter,
            expectedGenerationParameter,
            includeSnapshotParameter,
            timeoutParameter
        ])

    private static let pageSelectDescriptor = CommandDescriptor(
        method: .pageSelect, summary: "Select options of a select element by value or label.", isMutating: true,
        parameters: [
            sessionParameter,
            tabParameter,
            targetParameter,
            CommandParameter(
                "values", .stringList,
                summary: "Option values or labels to select; more than one needs a multiple select."),
            expectedGenerationParameter,
            includeSnapshotParameter,
            timeoutParameter
        ])

    private static let pageDragDescriptor = CommandDescriptor(
        method: .pageDrag, summary: "Drag one element onto another.", isMutating: true,
        parameters: [
            sessionParameter,
            tabParameter,
            CommandParameter("source", .string, summary: "Element to drag: \(targetForms)."),
            CommandParameter("destination", .string, summary: "Element to drop on: \(targetForms)."),
            expectedGenerationParameter,
            includeSnapshotParameter,
            timeoutParameter
        ])

    private static let pageScrollDescriptor = CommandDescriptor(
        method: .pageScroll, summary: "Turn the mouse wheel over an element, a viewport point, or the page.",
        isMutating: true,
        parameters: [
            sessionParameter,
            tabParameter,
            CommandParameter(
                "target", .string, isRequired: false,
                summary: "Optional \(targetForms) to scroll over. Not together with x and y."),
            CommandParameter(
                "x", .number, isRequired: false,
                summary: "Viewport X coordinate in CSS pixels. Needs y; defaults to the viewport center."),
            CommandParameter(
                "y", .number, isRequired: false,
                summary: "Viewport Y coordinate in CSS pixels. Needs x; defaults to the viewport center."),
            CommandParameter(
                "deltaX", .number, isRequired: false, summary: "Horizontal wheel delta in CSS pixels. Defaults to 0."),
            CommandParameter(
                "deltaY", .number, isRequired: false,
                summary: "Vertical wheel delta in CSS pixels. Defaults to 400 when deltaX is not given either."),
            expectedGenerationParameter,
            includeSnapshotParameter,
            timeoutParameter
        ])
}
