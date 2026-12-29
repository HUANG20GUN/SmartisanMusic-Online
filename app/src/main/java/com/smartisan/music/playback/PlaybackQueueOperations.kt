package com.smartisan.music.playback

import android.os.Bundle
import androidx.media3.common.MediaItem
import androidx.media3.common.Player
import androidx.media3.session.MediaController
import com.smartisan.music.isExternalAudioLaunchItem
import com.smartisan.music.online.isNetEasePlaybackItem
import kotlin.random.Random


/**
 * 单次队列命令最多携带的曲目数。
 *
 * 队列是通过 binder 把每个 MediaItem 序列化成 Bundle 一次性发出去的；列表上千首时
 * 序列化体积会到几十 MB，直接卡死界面甚至抛 TransactionTooLargeException。
 * 这里按播放起点截一个窗口，既保留连续播放，也把命令体积压到安全范围。
 */
private const val MaxQueueItemsPerCommand = 500

private fun windowQueueForCommand(
    mediaItems: List<MediaItem>,
    startIndex: Int,
): Pair<List<MediaItem>, Int> {
    if (mediaItems.size <= MaxQueueItemsPerCommand) {
        return mediaItems to startIndex
    }
    val half = MaxQueueItemsPerCommand / 2
    val maxFrom = (mediaItems.size - MaxQueueItemsPerCommand).coerceAtLeast(0)
    val from = (startIndex - half).coerceAtMost(maxFrom).coerceAtLeast(0)
    val to = (from + MaxQueueItemsPerCommand).coerceAtMost(mediaItems.size)
    return mediaItems.subList(from, to).toList() to (startIndex - from).coerceAtLeast(0)
}

internal fun Player?.replaceQueueAndPlay(
    mediaItems: List<MediaItem>,
    startIndex: Int = 0,
    shuffleModeEnabled: Boolean = false,
) {
    val player = this ?: return
    val safeStartIndex = playbackQueueStartIndex(
        itemCount = mediaItems.size,
        startIndex = startIndex,
    ) ?: return
    if (player is MediaController) {
        val (windowedItems, windowedStart) = windowQueueForCommand(mediaItems, safeStartIndex)
        player.sendReplaceQueueAndPlayCommand(
            mediaItems = windowedItems,
            startIndex = windowedStart,
            shuffleModeEnabled = shuffleModeEnabled,
        )
        return
    }
    player.replaceQueueAndPlayDirect(
        mediaItems = mediaItems,
        startIndex = safeStartIndex,
        shuffleModeEnabled = shuffleModeEnabled,
    )
}

internal fun Player.replaceQueueAndPlayDirect(
    mediaItems: List<MediaItem>,
    startIndex: Int,
    shuffleModeEnabled: Boolean = false,
) {
    val safeStartIndex = playbackQueueStartIndex(
        itemCount = mediaItems.size,
        startIndex = startIndex,
    ) ?: return
    this.shuffleModeEnabled = shuffleModeEnabled
    playWhenReady = true
    setMediaItems(mediaItems, safeStartIndex, 0L)
    prepare()
    play()
}

internal fun Player?.replaceQueueAndPlayShuffled(
    mediaItems: List<MediaItem>,
    random: Random = Random.Default,
) {
    val player = this ?: return
    if (mediaItems.isEmpty()) {
        return
    }
    player.replaceQueueAndPlay(
        mediaItems = mediaItems,
        startIndex = random.nextInt(mediaItems.size),
        shuffleModeEnabled = true,
    )
}

internal fun playbackQueueStartIndex(
    itemCount: Int,
    startIndex: Int,
): Int? {
    if (itemCount <= 0) {
        return null
    }
    return startIndex.coerceIn(0, itemCount - 1)
}

internal val MediaItem.stableKey: String?
    get() = mediaMetadata.extras
        ?.getString(LocalAudioLibrary.StableKeyExtraKey)
        ?.trim()
        ?.takeIf(String::isNotEmpty)

internal fun Player.deduplicateQueueCandidates(candidates: List<MediaItem>): List<MediaItem> {
    if (candidates.isEmpty()) {
        return emptyList()
    }
    val seenStableKeys = linkedSetOf<String>()
    val seenMediaIds = linkedSetOf<String>()
    val seenMediaIdsWithoutStableKey = linkedSetOf<String>()
    for (index in 0 until mediaItemCount) {
        val item = getMediaItemAt(index)
        val mediaId = item.mediaId.trim().takeIf(String::isNotEmpty)
        val stableKey = item.stableKey
        stableKey?.let(seenStableKeys::add)
        mediaId?.let(seenMediaIds::add)
        if (stableKey == null) {
            mediaId?.let(seenMediaIdsWithoutStableKey::add)
        }
    }
    return candidates.filter { item ->
        if (item.isExternalAudioLaunchItem() || item.isNetEasePlaybackItem()) {
            return@filter true
        }
        val stableKey = item.stableKey
        val mediaId = item.mediaId.trim()
        val normalizedMediaId = mediaId.takeIf(String::isNotEmpty)
        val alreadyQueued = if (stableKey != null) {
            stableKey in seenStableKeys ||
                normalizedMediaId?.let(seenMediaIdsWithoutStableKey::contains) == true
        } else {
            normalizedMediaId?.let(seenMediaIds::contains) == true
        }
        if (alreadyQueued) {
            false
        } else {
            stableKey?.let(seenStableKeys::add)
            normalizedMediaId?.let(seenMediaIds::add)
            if (stableKey == null) {
                normalizedMediaId?.let(seenMediaIdsWithoutStableKey::add)
            }
            true
        }
    }
}

internal fun Player?.removeMediaItemsByMediaIds(mediaIds: Set<String>) {
    val player = this ?: return
    val normalizedMediaIds = mediaIds.asSequence()
        .map(String::trim)
        .filter(String::isNotEmpty)
        .toSet()
    if (normalizedMediaIds.isEmpty()) {
        return
    }

    for (index in player.mediaItemCount - 1 downTo 0) {
        if (player.getMediaItemAt(index).mediaId in normalizedMediaIds) {
            player.removeMediaItem(index)
        }
    }
}

internal fun Player?.removeMediaItemsMatching(predicate: (MediaItem) -> Boolean) {
    val player = this ?: return
    var rangeEnd = player.mediaItemCount
    var index = rangeEnd - 1
    while (index >= 0) {
        if (!predicate(player.getMediaItemAt(index))) {
            rangeEnd = index
            index -= 1
            continue
        }

        var rangeStart = index
        while (rangeStart > 0 && predicate(player.getMediaItemAt(rangeStart - 1))) {
            rangeStart -= 1
        }
        player.removeMediaItems(rangeStart, rangeEnd)
        rangeEnd = rangeStart
        index = rangeStart - 1
    }
}

internal fun MediaItem.withPlaybackRating(score: Int): MediaItem {
    val normalizedScore = score.coerceIn(0, 5)
    val extras = Bundle(mediaMetadata.extras ?: Bundle()).apply {
        RatingExtraKeys.forEach(::remove)
        if (normalizedScore > 0) {
            putLong(LocalAudioLibrary.RatingExtraKey, normalizedScore.toLong())
        }
    }
    val metadata = mediaMetadata.buildUpon()
        .setExtras(extras)
        .build()
    return buildUpon()
        .setMediaMetadata(metadata)
        .build()
}

private val RatingExtraKeys = listOf(
    LocalAudioLibrary.RatingExtraKey,
    "star",
    "score",
    "rating",
    "play_score",
)
