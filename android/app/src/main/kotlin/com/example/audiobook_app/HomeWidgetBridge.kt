package com.example.audiobook_app

import android.content.Context
import android.content.Intent
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.lang.ref.WeakReference

/**
 * Bridges Flutter's HomeWidgetController with Android's AppWidgetProvider.
 *
 * Attached to the shared FlutterEngine using applicationContext so background
 * playback updates and widget controls keep working even if MainActivity is
 * closed while AudioService remains alive.
 */
object HomeWidgetBridge {
    const val CHANNEL_NAME = "dogreader/home_widget"
    const val EXTRA_WIDGET_ACTION = "dogreader_widget_action"
    const val EXTRA_BOOK_ID = "dogreader_widget_book_id"
    const val EXTRA_CHAPTER_INDEX = "dogreader_widget_chapter_index"

    const val LAUNCH_OPEN = "open"
    const val LAUNCH_PLAY = "play"

    const val CONTROL_PLAY_PAUSE = "play_pause"
    const val CONTROL_REWIND = "rewind"
    const val CONTROL_FAST_FORWARD = "fast_forward"

    private val mainHandler = Handler(Looper.getMainLooper())
    private var attachedEngineRef: WeakReference<FlutterEngine>? = null
    private var channel: MethodChannel? = null
    private var appContext: Context? = null

    @Volatile
    private var liveSessionActive: Boolean = false

    private var launchListenerReady: Boolean = false
    private var pendingLaunch: Map<String, Any>? = null

    fun attach(context: Context, flutterEngine: FlutterEngine) {
        val applicationContext = context.applicationContext
        appContext = applicationContext
        if (attachedEngineRef?.get() === flutterEngine && channel != null) {
            return
        }
        attachedEngineRef = WeakReference(flutterEngine)
        val methodChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL_NAME)
        methodChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "updateState" -> {
                    val args = call.arguments as? Map<*, *>
                    if (args == null) {
                        result.error("invalid_args", "Expected widget state map", null)
                        return@setMethodCallHandler
                    }
                    val state = HomeWidgetState(
                        bookId = (args["bookId"] as? String).orEmpty(),
                        bookTitle = (args["bookTitle"] as? String).orEmpty(),
                        chapterTitle = (args["chapterTitle"] as? String).orEmpty(),
                        author = (args["author"] as? String).orEmpty(),
                        chapterIndex = (args["chapterIndex"] as? Number)?.toInt() ?: 0,
                        coverPath = (args["coverPath"] as? String).orEmpty(),
                        isPlaying = args["isPlaying"] as? Boolean ?: false,
                        hasAudio = args["hasAudio"] as? Boolean ?: false,
                        progressPercent = (args["progressPercent"] as? Number)?.toInt() ?: -1,
                        progressLabel = (args["progressLabel"] as? String).orEmpty(),
                        updatedAtMs = System.currentTimeMillis(),
                    )
                    liveSessionActive = args["hasActiveSession"] as? Boolean ?: false
                    HomeWidgetStore.save(applicationContext, state)
                    DogreaderWidgetProvider.updateAll(applicationContext)
                    result.success(null)
                }

                "takePendingLaunch" -> {
                    launchListenerReady = true
                    val launch = pendingLaunch
                    pendingLaunch = null
                    result.success(launch)
                }

                else -> result.notImplemented()
            }
        }
        channel = methodChannel
    }

    fun onActivityDetached() {
        // Keep the MethodChannel bound to the shared FlutterEngine so AudioService
        // background updates continue, but buffer future launch intents until the
        // UI screen re-subscribes.
        launchListenerReady = false
    }

    fun hasLiveSession(): Boolean =
        liveSessionActive && channel != null && attachedEngineRef?.get() != null

    fun dispatchControl(action: String): Boolean {
        val activeChannel = channel ?: return false
        if (attachedEngineRef?.get() == null || !liveSessionActive) {
            return false
        }
        mainHandler.post {
            try {
                activeChannel.invokeMethod("widgetControl", mapOf("action" to action))
            } catch (_: Exception) {
                // Engine may have torn down concurrently; next widget refresh reconciles.
                liveSessionActive = false
                appContext?.let { DogreaderWidgetProvider.updateAll(it) }
            }
        }
        return true
    }

    fun acceptLaunchIntent(intent: Intent?) {
        if (intent == null) return
        val action = intent.getStringExtra(EXTRA_WIDGET_ACTION) ?: return
        val bookId = intent.getStringExtra(EXTRA_BOOK_ID).orEmpty()
        val chapterIndex = intent.getIntExtra(EXTRA_CHAPTER_INDEX, 0)
        // Consume once so activity recreation does not replay the launch action.
        intent.removeExtra(EXTRA_WIDGET_ACTION)
        intent.removeExtra(EXTRA_BOOK_ID)
        intent.removeExtra(EXTRA_CHAPTER_INDEX)

        val payload = mapOf<String, Any>(
            "action" to action,
            "bookId" to bookId,
            "chapterIndex" to chapterIndex,
        )
        if (launchListenerReady && channel != null) {
            mainHandler.post {
                try {
                    channel?.invokeMethod("widgetLaunch", payload)
                } catch (_: Exception) {
                    pendingLaunch = payload
                }
            }
        } else {
            pendingLaunch = payload
        }
    }
}
