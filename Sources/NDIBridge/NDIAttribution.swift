import Foundation

/// Texts the NDI licence requires the app to show. See docs/NDI.md.
public enum NDIAttribution {
    public static let trademark = "NDI® is a registered trademark of Vizrt NDI AB"
    public static let copyright = "NDI® SDK Copyright © 2023-2026 Vizrt NDI AB. All rights reserved."
    /// Show next to every place where NDI sources are chosen, and in the About box.
    public static let websiteURL = URL(string: "https://ndi.video/")!
}
