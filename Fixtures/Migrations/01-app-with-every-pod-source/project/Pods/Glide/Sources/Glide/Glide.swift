public enum Glide {
    /// Smoothstep easing between 0 and 1.
    public static func ease(_ t: Double) -> Double { t * t * (3 - 2 * t) }
}
