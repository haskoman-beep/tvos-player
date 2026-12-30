/// Shade behind the player's control bar and times, in every bar style. Opacity of black: `top` at the upper edge of the
/// content, `bottom` at the screen edge, and a short fade above the content. `top` keeps white text at 4.5:1 or more
/// also over a white picture.
public enum ControlBarShade {
    public static let top = 0.55
    public static let bottom = 0.85
    /// Height of the fade above the content in points.
    public static let fade = 90.0
}
