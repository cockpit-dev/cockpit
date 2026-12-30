package dev.cockpit.flutter_cockpit

import android.app.Activity
import android.graphics.Bitmap
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.view.PixelCopy
import android.view.View
import android.view.ViewGroup
import io.flutter.embedding.android.FlutterImageView
import io.flutter.embedding.android.FlutterSurfaceView
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.util.concurrent.Executors

class FlutterCockpitPlugin : FlutterPlugin, ActivityAware {
    private lateinit var captureChannel: MethodChannel
    private lateinit var recordingChannel: MethodChannel
    private lateinit var viewportChannel: MethodChannel
    private lateinit var recordingCoordinator: FlutterCockpitRecordingCoordinator
    private val mainHandler = Handler(Looper.getMainLooper())
    private val captureExecutor = Executors.newSingleThreadExecutor()
    private var activity: Activity? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        recordingCoordinator = FlutterCockpitRecordingCoordinator(binding.applicationContext)
        captureChannel = MethodChannel(binding.binaryMessenger, CAPTURE_CHANNEL_NAME)
        captureChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "queryNativeCaptureAvailability" ->
                    result.success(activity != null && supportsWindowPixelCopy())
                "captureAcceptanceScreenshot" -> captureAcceptanceScreenshot(result)
                else -> result.notImplemented()
            }
        }
        recordingChannel = MethodChannel(binding.binaryMessenger, RECORDING_CHANNEL_NAME)
        recordingChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "queryRecordingCapabilities" -> recordingCoordinator.queryCapabilities(result)
                "startRecording" -> recordingCoordinator.startRecording(call, result)
                "cancelRecordingStart" -> recordingCoordinator.cancelStart(result)
                "stopRecording" -> recordingCoordinator.stopRecording(result)
                else -> result.notImplemented()
            }
        }
        viewportChannel = MethodChannel(binding.binaryMessenger, VIEWPORT_CHANNEL_NAME)
        viewportChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "queryViewportAvailability" ->
                    result.success(
                        mapOf(
                            "available" to false,
                            "reason" to "fixedMobileViewport",
                            "alternatives" to listOf("changeOrientation", "selectAnotherDevice"),
                        ),
                    )
                "resizeViewport" ->
                    result.error(
                        "fixedMobileViewport",
                        "Android viewport size is controlled by the selected device.",
                        mapOf("alternatives" to listOf("changeOrientation", "selectAnotherDevice")),
                    )
                else -> result.notImplemented()
            }
        }
    }

    private fun supportsWindowPixelCopy(): Boolean =
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.O

    private fun captureAcceptanceScreenshot(result: MethodChannel.Result) {
        val currentActivity = activity
        if (currentActivity == null) {
            result.error("noActivity", "Native capture requires an attached Activity.", null)
            return
        }
        if (!supportsWindowPixelCopy()) {
            result.error(
                "captureUnavailable",
                "Window PixelCopy capture requires Android API 26 or newer.",
                null,
            )
            return
        }

        val decorView = currentActivity.window.decorView
        val flutterSurface = findFlutterSurface(decorView)
        val validSurface = flutterSurface?.holder?.surface?.takeIf { it.isValid }
        val surfaceMode =
            selectSurfaceMode(
                flutterSurfaceValid = validSurface != null,
                hybridCompositionActive = hasActiveFlutterImageView(decorView),
            )
        val width: Int
        val height: Int
        if (surfaceMode == CockpitCaptureSurfaceMode.Surface && flutterSurface != null && validSurface != null) {
            width = flutterSurface.width
            height = flutterSurface.height
        } else {
            width = decorView.width
            height = decorView.height
        }
        if (width <= 0 || height <= 0) {
            result.error("invalidDimensions", "Activity window is not ready for capture.", null)
            return
        }

        val bitmap =
            try {
                Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
            } catch (error: Exception) {
                result.error(
                    "captureFailed",
                    error.message ?: "Unable to allocate a native screenshot bitmap.",
                    null,
                )
                return
            }

        try {
            val callback = PixelCopy.OnPixelCopyFinishedListener { copyResult ->
                if (copyResult != PixelCopy.SUCCESS) {
                    bitmap.recycle()
                    result.error(
                        "captureFailed",
                        "PixelCopy failed with code $copyResult.",
                        null,
                    )
                    return@OnPixelCopyFinishedListener
                }

                try {
                    captureExecutor.execute {
                        try {
                            val stream = ByteArrayOutputStream()
                            val encoded = bitmap.compress(Bitmap.CompressFormat.PNG, 100, stream)
                            if (!encoded) {
                                mainHandler.post {
                                    result.error(
                                        "encodeFailed",
                                        "Failed to encode native screenshot as PNG.",
                                        null,
                                    )
                                }
                                return@execute
                            }

                            val bytes = stream.toByteArray()
                            mainHandler.post {
                                result.success(
                                    mapOf<String, Any>(
                                        "bytes" to bytes,
                                    ),
                                )
                            }
                        } catch (error: Exception) {
                            mainHandler.post {
                                result.error(
                                    "captureFailed",
                                    error.message ?: "Native screenshot capture failed.",
                                    null,
                                )
                            }
                        } finally {
                            bitmap.recycle()
                        }
                    }
                } catch (error: Exception) {
                    bitmap.recycle()
                    result.error(
                        "captureFailed",
                        error.message ?: "Unable to encode native screenshot.",
                        null,
                    )
                }
            }
            if (surfaceMode == CockpitCaptureSurfaceMode.Surface && validSurface != null) {
                PixelCopy.request(validSurface, bitmap, callback, mainHandler)
            } else {
                PixelCopy.request(currentActivity.window, bitmap, callback, mainHandler)
            }
        } catch (error: Exception) {
            bitmap.recycle()
            result.error(
                "captureFailed",
                error.message ?: "Unable to schedule native screenshot capture.",
                null,
            )
        }
    }

    /**
     * Finds the engine-owned Flutter surface view. The exact-type match
     * matters: matching any [android.view.SurfaceView] can grab an app-owned
     * media or map surface, and a paused Flutter surface still reports valid
     * while holding a stale frame, so callers must pair this with
     * [hasActiveFlutterImageView] before copying.
     */
    private fun findFlutterSurface(view: View): FlutterSurfaceView? {
        if (view is FlutterSurfaceView && view.holder.surface.isValid) {
            return view
        }
        if (view is ViewGroup) {
            for (index in 0 until view.childCount) {
                findFlutterSurface(view.getChildAt(index))?.let { return it }
            }
        }
        return null
    }

    /** Whether hybrid composition is currently rendering through an image view. */
    private fun hasActiveFlutterImageView(view: View): Boolean {
        if (view is FlutterImageView &&
            view.visibility == View.VISIBLE &&
            view.isAttachedToWindow
        ) {
            return true
        }
        if (view is ViewGroup) {
            for (index in 0 until view.childCount) {
                if (hasActiveFlutterImageView(view.getChildAt(index))) return true
            }
        }
        return false
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        captureChannel.setMethodCallHandler(null)
        recordingChannel.setMethodCallHandler(null)
        viewportChannel.setMethodCallHandler(null)
        recordingCoordinator.detachFromEngine()
        captureExecutor.shutdown()
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activity = binding.activity
        recordingCoordinator.attachActivity(binding)
    }

    override fun onDetachedFromActivityForConfigChanges() {
        recordingCoordinator.detachActivityForConfigChanges()
        activity = null
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        activity = binding.activity
        recordingCoordinator.attachActivity(binding)
    }

    override fun onDetachedFromActivity() {
        recordingCoordinator.detachActivityPermanently()
        activity = null
    }

    private companion object {
        const val CAPTURE_CHANNEL_NAME = "dev.cockpit.flutter_cockpit/capture"
        const val RECORDING_CHANNEL_NAME = "dev.cockpit.flutter_cockpit/recording"
        const val VIEWPORT_CHANNEL_NAME = "dev.cockpit.flutter_cockpit/viewport"
    }
}
