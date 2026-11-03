package dev.cockpit.flutter_cockpit

import org.junit.Assert.assertEquals
import org.junit.Test

class FlutterCockpitCaptureSurfacePolicyTest {
    @Test
    fun hybridCompositionForcesWindowEvenWithValidFlutterSurface() {
        assertEquals(
            CockpitCaptureSurfaceMode.Window,
            selectSurfaceMode(
                flutterSurfaceValid = true,
                hybridCompositionActive = true,
            ),
        )
    }

    @Test
    fun hybridCompositionWithoutFlutterSurfaceUsesWindow() {
        assertEquals(
            CockpitCaptureSurfaceMode.Window,
            selectSurfaceMode(
                flutterSurfaceValid = false,
                hybridCompositionActive = true,
            ),
        )
    }

    @Test
    fun validFlutterSurfaceWithoutHybridCompositionUsesSurface() {
        assertEquals(
            CockpitCaptureSurfaceMode.Surface,
            selectSurfaceMode(
                flutterSurfaceValid = true,
                hybridCompositionActive = false,
            ),
        )
    }

    @Test
    fun missingFlutterSurfaceWithoutHybridCompositionUsesWindow() {
        assertEquals(
            CockpitCaptureSurfaceMode.Window,
            selectSurfaceMode(
                flutterSurfaceValid = false,
                hybridCompositionActive = false,
            ),
        )
    }
}
