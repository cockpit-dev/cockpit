package dev.cockpit.flutter_cockpit

/**
 * PixelCopy source chosen for native screenshot capture.
 */
enum class CockpitCaptureSurfaceMode {
    /**
     * Copy from the Flutter [io.flutter.embedding.android.FlutterSurfaceView]
     * surface.
     */
    Surface,

    /**
     * Copy from the activity [android.view.Window] buffer.
     */
    Window,
}

/**
 * Chooses which PixelCopy source captures the live screen content.
 *
 * Under hybrid composition the engine renders Flutter content into a
 * [io.flutter.embedding.android.FlutterImageView] and hosts native views in
 * FlutterMutatorView, both composited into the window buffer. The paused
 * [io.flutter.embedding.android.FlutterSurfaceView] keeps a valid surface
 * that still holds the pre-switch frame, so copying that surface silently
 * returns a stale screenshot. Window capture is therefore mandatory whenever
 * hybrid composition is active, even when the Flutter surface reports valid.
 *
 * Without hybrid composition, a valid Flutter surface already holds the
 * rasterized Flutter content (texture-layer hybrid composition included), so
 * a surface copy is both cheaper and free of window-level overlays. When the
 * Flutter surface is gone, the window buffer is the only source left.
 */
fun selectSurfaceMode(
    flutterSurfaceValid: Boolean,
    hybridCompositionActive: Boolean,
): CockpitCaptureSurfaceMode = when {
    hybridCompositionActive -> CockpitCaptureSurfaceMode.Window
    flutterSurfaceValid -> CockpitCaptureSurfaceMode.Surface
    else -> CockpitCaptureSurfaceMode.Window
}
