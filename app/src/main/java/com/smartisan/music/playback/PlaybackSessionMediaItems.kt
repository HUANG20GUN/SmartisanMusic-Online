package com.smartisan.music.playback

import androidx.media3.common.MediaItem
import com.smartisan.music.isExternalAudioLaunchItem
import com.smartisan.music.online.isNetEasePlaybackItem

internal fun MediaItem.canResolveDirectSessionPlaybackItem(): Boolean {
    return isExternalAudioLaunchItem() || isNetEasePlaybackItem()
}

internal fun MediaItem.toDirectSessionPlaybackItemOrNull(): MediaItem? {
    return takeIf { it.isExternalAudioLaunchItem() || it.isNetEasePlaybackItem() }
}

internal fun List<MediaItem>.resolveDirectSessionPlaybackItemsOrNull(): MutableList<MediaItem>? {
    val resolvedItems = ArrayList<MediaItem>(size)
    for (item in this) {
        resolvedItems += item.toDirectSessionPlaybackItemOrNull() ?: return null
    }
    return resolvedItems
}
