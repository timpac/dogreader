package com.example.audiobook_app

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.os.Build
import android.os.Bundle
import android.util.SizeF
import android.view.View
import android.widget.RemoteViews
import java.io.File

class DogreaderWidgetProvider : AppWidgetProvider() {

    companion object {
        const val ACTION_PLAY_PAUSE = "com.example.audiobook_app.widget.ACTION_PLAY_PAUSE"
        const val ACTION_REWIND = "com.example.audiobook_app.widget.ACTION_REWIND"
        const val ACTION_FAST_FORWARD = "com.example.audiobook_app.widget.ACTION_FAST_FORWARD"

        private const val REQ_OPEN = 4101
        private const val REQ_LAUNCH_PLAY = 4102
        private const val REQ_BROADCAST_PLAY_PAUSE = 4103
        private const val REQ_BROADCAST_REWIND = 4104
        private const val REQ_BROADCAST_FORWARD = 4105

        private const val COVER_WIDTH_PX = 144
        private const val COVER_HEIGHT_PX = 186
        private const val COVER_CORNER_RADIUS_PX = 20f

        fun updateAll(context: Context) {
            val manager = AppWidgetManager.getInstance(context)
            val component = ComponentName(context, DogreaderWidgetProvider::class.java)
            val ids = manager.getAppWidgetIds(component)
            if (ids == null || ids.isEmpty()) return
            updateWidgets(context, manager, ids)
        }

        private fun updateWidgets(
            context: Context,
            manager: AppWidgetManager,
            appWidgetIds: IntArray,
        ) {
            val state = HomeWidgetStore.load(context)
            val liveSession = HomeWidgetBridge.hasLiveSession()
            val coverBitmap = decodeRoundedCover(state.coverPath)

            for (appWidgetId in appWidgetIds) {
                val views = buildResponsiveViews(context, manager, appWidgetId, state, liveSession, coverBitmap)
                manager.updateAppWidget(appWidgetId, views)
            }
        }

        private fun buildResponsiveViews(
            context: Context,
            manager: AppWidgetManager,
            appWidgetId: Int,
            state: HomeWidgetState,
            liveSession: Boolean,
            coverBitmap: Bitmap?,
        ): RemoteViews {
            val expanded = buildViews(
                context = context,
                layoutRes = R.layout.widget_dogreader_expanded,
                state = state,
                liveSession = liveSession,
                coverBitmap = coverBitmap,
                hasStatusAndProgress = true,
                hasSkipButtons = true,
            )
            val compact = buildViews(
                context = context,
                layoutRes = R.layout.widget_dogreader_compact,
                state = state,
                liveSession = liveSession,
                coverBitmap = coverBitmap,
                hasStatusAndProgress = false,
                hasSkipButtons = true,
            )
            val narrow = buildViews(
                context = context,
                layoutRes = R.layout.widget_dogreader_compact_narrow,
                state = state,
                liveSession = liveSession,
                coverBitmap = coverBitmap,
                hasStatusAndProgress = false,
                hasSkipButtons = false,
            )

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                val sizeMapping = mapOf(
                    SizeF(140f, 50f) to narrow,
                    SizeF(240f, 50f) to compact,
                    SizeF(240f, 118f) to expanded,
                )
                return RemoteViews(sizeMapping)
            }

            val options = manager.getAppWidgetOptions(appWidgetId)
            val minWidth = options.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH, 250)
            val minHeight = options.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT, 120)
            return when {
                minHeight >= 118 -> expanded
                minWidth >= 240 -> compact
                else -> narrow
            }
        }

        private fun buildViews(
            context: Context,
            layoutRes: Int,
            state: HomeWidgetState,
            liveSession: Boolean,
            coverBitmap: Bitmap?,
            hasStatusAndProgress: Boolean,
            hasSkipButtons: Boolean,
        ): RemoteViews {
            val views = RemoteViews(context.packageName, layoutRes)
            // After process restart/reboot, never display a stale playing state.
            val effectivePlaying = liveSession && state.isPlaying

            val title = if (state.hasBook) {
                state.bookTitle
            } else {
                context.getString(R.string.widget_default_title)
            }
            val subtitle = when {
                state.hasBook && state.chapterTitle.isNotEmpty() -> state.chapterTitle
                state.hasBook && state.author.isNotEmpty() -> state.author
                else -> context.getString(R.string.widget_default_subtitle)
            }

            views.setTextViewText(R.id.widget_title, title)
            views.setTextViewText(R.id.widget_subtitle, subtitle)

            if (coverBitmap != null) {
                views.setImageViewBitmap(R.id.widget_cover_image, coverBitmap)
                views.setViewVisibility(R.id.widget_cover_image, View.VISIBLE)
                views.setViewVisibility(R.id.widget_cover_placeholder, View.GONE)
            } else {
                views.setViewVisibility(R.id.widget_cover_image, View.GONE)
                views.setViewVisibility(R.id.widget_cover_placeholder, View.VISIBLE)
            }

            if (hasStatusAndProgress) {
                val statusText = when {
                    effectivePlaying -> context.getString(R.string.widget_status_playing)
                    liveSession -> context.getString(R.string.widget_status_paused)
                    else -> context.getString(R.string.widget_status_idle)
                }
                views.setTextViewText(R.id.widget_status, statusText)

                if (state.progressLabel.isNotEmpty() && state.hasBook) {
                    views.setTextViewText(R.id.widget_progress_label, state.progressLabel)
                    views.setViewVisibility(R.id.widget_progress_label, View.VISIBLE)
                } else {
                    views.setViewVisibility(R.id.widget_progress_label, View.GONE)
                }

                if (state.progressPercent in 0..100 && state.hasBook) {
                    views.setProgressBar(R.id.widget_progress_bar, 100, state.progressPercent, false)
                    views.setViewVisibility(R.id.widget_progress_bar, View.VISIBLE)
                } else {
                    views.setViewVisibility(R.id.widget_progress_bar, View.GONE)
                }
            }

            views.setImageViewResource(
                R.id.widget_btn_play_pause,
                if (effectivePlaying) R.drawable.ic_widget_pause else R.drawable.ic_widget_play,
            )
            views.setContentDescription(
                R.id.widget_btn_play_pause,
                context.getString(if (effectivePlaying) R.string.widget_cd_pause else R.string.widget_cd_play),
            )

            // Tapping the body/cover always opens Dog Reader directly via Activity PendingIntent.
            val openPendingIntent = buildLaunchPendingIntent(
                context = context,
                requestCode = REQ_OPEN,
                action = HomeWidgetBridge.LAUNCH_OPEN,
                state = state,
            )
            views.setOnClickPendingIntent(R.id.widget_open_area, openPendingIntent)

            if (liveSession) {
                views.setOnClickPendingIntent(
                    R.id.widget_btn_play_pause,
                    buildControlBroadcast(context, REQ_BROADCAST_PLAY_PAUSE, ACTION_PLAY_PAUSE),
                )
                if (hasSkipButtons) {
                    views.setOnClickPendingIntent(
                        R.id.widget_btn_rewind,
                        buildControlBroadcast(context, REQ_BROADCAST_REWIND, ACTION_REWIND),
                    )
                    views.setOnClickPendingIntent(
                        R.id.widget_btn_forward,
                        buildControlBroadcast(context, REQ_BROADCAST_FORWARD, ACTION_FAST_FORWARD),
                    )
                }
            } else {
                // When no audio session is live in memory, use Activity PendingIntents so
                // Android 12+ background activity launch restrictions never block a tap.
                views.setOnClickPendingIntent(
                    R.id.widget_btn_play_pause,
                    buildLaunchPendingIntent(
                        context = context,
                        requestCode = REQ_LAUNCH_PLAY,
                        action = HomeWidgetBridge.LAUNCH_PLAY,
                        state = state,
                    ),
                )
                if (hasSkipButtons) {
                    views.setOnClickPendingIntent(R.id.widget_btn_rewind, openPendingIntent)
                    views.setOnClickPendingIntent(R.id.widget_btn_forward, openPendingIntent)
                }
            }

            return views
        }

        private fun buildLaunchPendingIntent(
            context: Context,
            requestCode: Int,
            action: String,
            state: HomeWidgetState,
        ): PendingIntent {
            val intent = Intent(context, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
                putExtra(HomeWidgetBridge.EXTRA_WIDGET_ACTION, action)
                putExtra(HomeWidgetBridge.EXTRA_BOOK_ID, state.bookId)
                putExtra(HomeWidgetBridge.EXTRA_CHAPTER_INDEX, state.chapterIndex)
            }
            return PendingIntent.getActivity(
                context,
                requestCode,
                intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
        }

        private fun buildControlBroadcast(
            context: Context,
            requestCode: Int,
            action: String,
        ): PendingIntent {
            val intent = Intent(context, DogreaderWidgetProvider::class.java).apply {
                this.action = action
            }
            return PendingIntent.getBroadcast(
                context,
                requestCode,
                intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
        }

        private fun decodeRoundedCover(path: String): Bitmap? {
            if (path.isEmpty()) return null
            val file = File(path)
            if (!file.exists() || !file.isFile || file.length() <= 0L) return null
            return try {
                val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                BitmapFactory.decodeFile(file.absolutePath, bounds)
                if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null

                var sampleSize = 1
                while (
                    bounds.outWidth / (sampleSize * 2) >= COVER_WIDTH_PX &&
                    bounds.outHeight / (sampleSize * 2) >= COVER_HEIGHT_PX
                ) {
                    sampleSize *= 2
                }
                val decodeOpts = BitmapFactory.Options().apply { inSampleSize = sampleSize }
                val decoded = BitmapFactory.decodeFile(file.absolutePath, decodeOpts) ?: return null
                val rounded = cropAndRound(decoded, COVER_WIDTH_PX, COVER_HEIGHT_PX, COVER_CORNER_RADIUS_PX)
                if (rounded !== decoded) {
                    decoded.recycle()
                }
                rounded
            } catch (_: Throwable) {
                null
            }
        }

        private fun cropAndRound(
            source: Bitmap,
            targetWidth: Int,
            targetHeight: Int,
            radius: Float,
        ): Bitmap {
            val output = Bitmap.createBitmap(targetWidth, targetHeight, Bitmap.Config.ARGB_8888)
            val canvas = Canvas(output)
            val path = Path().apply {
                addRoundRect(
                    RectF(0f, 0f, targetWidth.toFloat(), targetHeight.toFloat()),
                    radius,
                    radius,
                    Path.Direction.CW,
                )
            }
            canvas.clipPath(path)

            val scale = maxOf(
                targetWidth.toFloat() / source.width.toFloat(),
                targetHeight.toFloat() / source.height.toFloat(),
            )
            val dx = (targetWidth - source.width * scale) / 2f
            val dy = (targetHeight - source.height * scale) / 2f
            val matrix = Matrix().apply {
                setScale(scale, scale)
                postTranslate(dx, dy)
            }
            val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
            canvas.drawBitmap(source, matrix, paint)
            return output
        }
    }

    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
    ) {
        updateWidgets(context, appWidgetManager, appWidgetIds)
    }

    override fun onAppWidgetOptionsChanged(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetId: Int,
        newOptions: Bundle,
    ) {
        updateWidgets(context, appWidgetManager, intArrayOf(appWidgetId))
    }

    override fun onReceive(context: Context, intent: Intent) {
        super.onReceive(context, intent)
        val control = when (intent.action) {
            ACTION_PLAY_PAUSE -> HomeWidgetBridge.CONTROL_PLAY_PAUSE
            ACTION_REWIND -> HomeWidgetBridge.CONTROL_REWIND
            ACTION_FAST_FORWARD -> HomeWidgetBridge.CONTROL_FAST_FORWARD
            else -> return
        }
        if (!HomeWidgetBridge.dispatchControl(control)) {
            // Process restarted without a live audio session: reconcile widget state
            // so buttons immediately switch to Activity PendingIntents, and attempt
            // to open the app cleanly if launcher grants widget launch exemption.
            updateAll(context)
            val state = HomeWidgetStore.load(context)
            val launchAction = if (control == HomeWidgetBridge.CONTROL_PLAY_PAUSE) {
                HomeWidgetBridge.LAUNCH_PLAY
            } else {
                HomeWidgetBridge.LAUNCH_OPEN
            }
            try {
                val launch = Intent(context, MainActivity::class.java).apply {
                    flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
                    putExtra(HomeWidgetBridge.EXTRA_WIDGET_ACTION, launchAction)
                    putExtra(HomeWidgetBridge.EXTRA_BOOK_ID, state.bookId)
                    putExtra(HomeWidgetBridge.EXTRA_CHAPTER_INDEX, state.chapterIndex)
                }
                context.startActivity(launch)
            } catch (_: Exception) {
                // Blocked by background activity launch policy; next tap uses Activity PendingIntent.
            }
        }
    }
}
