package com.smartisan.music.online

import android.net.Uri
import android.os.Bundle
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata

internal const val NetEaseMediaIdPrefix = "netease-"
internal const val NetEaseStreamScheme = "netease"
internal const val NetEaseItemExtraKey = "com.smartisan.music.extra.NETEASE_ITEM"
internal const val NetEaseSongIdExtraKey = "com.smartisan.music.extra.NETEASE_SONG_ID"
internal const val NetEaseLikedPlaylistSpecialType = 5

internal data class NetEaseSong(
    val id: Long,
    val name: String,
    val artist: String,
    val album: String,
    val coverUrl: String,
    val durationMs: Long,
)

internal data class NetEasePlaylist(
    val id: Long,
    val name: String,
    val coverUrl: String,
    val trackCount: Int,
    val isLikedPlaylist: Boolean,
    val isCreatedByMe: Boolean,
)

internal data class NetEaseAccount(
    val userId: Long,
    val nickname: String,
)

internal fun MediaItem.isNetEasePlaybackItem(): Boolean {
    return mediaId.startsWith(NetEaseMediaIdPrefix) ||
        mediaMetadata.extras?.getBoolean(NetEaseItemExtraKey, false) == true
}

internal fun MediaItem.netEaseSongId(): Long? {
    val fromExtras =
        mediaMetadata.extras
            ?.takeIf { it.containsKey(NetEaseSongIdExtraKey) }
            ?.getLong(NetEaseSongIdExtraKey)
            ?.takeIf { it > 0L }
    if (fromExtras != null) {
        return fromExtras
    }
    return mediaId.removePrefix(NetEaseMediaIdPrefix).toLongOrNull()
}

internal fun NetEaseSong.toMediaItem(): MediaItem {
    val extras = Bundle().apply {
        putBoolean(NetEaseItemExtraKey, true)
        putLong(NetEaseSongIdExtraKey, id)
    }
    val metadata = MediaMetadata.Builder()
        .setTitle(name)
        .setArtist(artist)
        .setAlbumTitle(album)
        .setAlbumArtist(artist)
        .setDurationMs(durationMs)
        .setIsBrowsable(false)
        .setIsPlayable(true)
        .setExtras(extras)
        .apply {
            coverUrl.takeIf(String::isNotBlank)?.let { setArtworkUri(Uri.parse(it)) }
        }
        .build()
    return MediaItem.Builder()
        .setMediaId("$NetEaseMediaIdPrefix$id")
        .setUri("$NetEaseStreamScheme://track/$id")
        .setMediaMetadata(metadata)
        .build()
}

internal fun NetEaseSong.durationText(): String {
    val totalSeconds = (durationMs / 1000L).coerceAtLeast(0L)
    return "%d:%02d".format(totalSeconds / 60, totalSeconds % 60)
}
