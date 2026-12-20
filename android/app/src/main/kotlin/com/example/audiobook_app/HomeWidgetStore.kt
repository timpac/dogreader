package com.example.audiobook_app

import android.content.Context

data class HomeWidgetState(
    val bookId: String = "",
    val bookTitle: String = "",
    val chapterTitle: String = "",
    val author: String = "",
    val chapterIndex: Int = 0,
    val coverPath: String = "",
    val isPlaying: Boolean = false,
    val hasAudio: Boolean = false,
    val progressPercent: Int = -1,
    val progressLabel: String = "",
    val updatedAtMs: Long = 0L,
) {
    val hasBook: Boolean
        get() = bookId.isNotEmpty() && bookTitle.isNotEmpty()
}

object HomeWidgetStore {
    private const val PREFS_NAME = "dogreader_home_widget"
    private const val KEY_BOOK_ID = "book_id"
    private const val KEY_BOOK_TITLE = "book_title"
    private const val KEY_CHAPTER_TITLE = "chapter_title"
    private const val KEY_AUTHOR = "author"
    private const val KEY_CHAPTER_INDEX = "chapter_index"
    private const val KEY_COVER_PATH = "cover_path"
    private const val KEY_IS_PLAYING = "is_playing"
    private const val KEY_HAS_AUDIO = "has_audio"
    private const val KEY_PROGRESS_PERCENT = "progress_percent"
    private const val KEY_PROGRESS_LABEL = "progress_label"
    private const val KEY_UPDATED_AT_MS = "updated_at_ms"

    fun load(context: Context): HomeWidgetState {
        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        return HomeWidgetState(
            bookId = prefs.getString(KEY_BOOK_ID, "") ?: "",
            bookTitle = prefs.getString(KEY_BOOK_TITLE, "") ?: "",
            chapterTitle = prefs.getString(KEY_CHAPTER_TITLE, "") ?: "",
            author = prefs.getString(KEY_AUTHOR, "") ?: "",
            chapterIndex = prefs.getInt(KEY_CHAPTER_INDEX, 0),
            coverPath = prefs.getString(KEY_COVER_PATH, "") ?: "",
            isPlaying = prefs.getBoolean(KEY_IS_PLAYING, false),
            hasAudio = prefs.getBoolean(KEY_HAS_AUDIO, false),
            progressPercent = prefs.getInt(KEY_PROGRESS_PERCENT, -1),
            progressLabel = prefs.getString(KEY_PROGRESS_LABEL, "") ?: "",
            updatedAtMs = prefs.getLong(KEY_UPDATED_AT_MS, 0L),
        )
    }

    fun save(context: Context, state: HomeWidgetState) {
        context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .edit()
            .putString(KEY_BOOK_ID, state.bookId)
            .putString(KEY_BOOK_TITLE, state.bookTitle)
            .putString(KEY_CHAPTER_TITLE, state.chapterTitle)
            .putString(KEY_AUTHOR, state.author)
            .putInt(KEY_CHAPTER_INDEX, state.chapterIndex)
            .putString(KEY_COVER_PATH, state.coverPath)
            .putBoolean(KEY_IS_PLAYING, state.isPlaying)
            .putBoolean(KEY_HAS_AUDIO, state.hasAudio)
            .putInt(KEY_PROGRESS_PERCENT, state.progressPercent)
            .putString(KEY_PROGRESS_LABEL, state.progressLabel)
            .putLong(KEY_UPDATED_AT_MS, state.updatedAtMs)
            .apply()
    }
}
