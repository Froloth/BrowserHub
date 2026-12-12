public import TerminalUI

/// The locked `editorial-amber` tokens of `docs/automated-chrome/tui-design/.design-env/tokens.json` (Warm
/// Graphite + Signal Amber, dark scheme) as terminal colors. Amber is the one signal color: the focused element,
/// the active link or control, the active select option, the focus-mode fold and the lease a person holds.
public enum TUITheme {
    /// `color.dark.accent` `#E5A024`.
    public static let accent = Color.rgb(red: 229, green: 160, blue: 36)
    /// `color.dark.textSecondary` `#9A9184`: inactive `[eN]` refs, fold chrome and metadata.
    public static let textSecondary = Color.rgb(red: 154, green: 145, blue: 132)
    /// `color.dark.success` `#52C97D`.
    public static let success = Color.rgb(red: 82, green: 201, blue: 125)
    /// `color.dark.danger` `#F87171`.
    public static let danger = Color.rgb(red: 248, green: 113, blue: 113)
    /// `color.dark.warning` `#E5A024`.
    public static let warning = Color.rgb(red: 229, green: 160, blue: 36)
    /// The left gutter that marks a fold, a select popover or a drawer in place of a nested box.
    public static let gutter = "▌ "
}
