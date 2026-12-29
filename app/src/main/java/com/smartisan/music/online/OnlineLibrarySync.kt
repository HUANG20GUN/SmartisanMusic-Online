package com.smartisan.music.online

import android.content.Context
import android.net.Uri
import android.os.Bundle
import com.smartisan.music.data.playlist.OnlineTrackEntity
import com.smartisan.music.data.playlist.PlaylistDatabase
import com.smartisan.music.data.playlist.PlaylistEntity
import com.smartisan.music.data.playlist.PlaylistEntryEntity
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/**
 * 把网易云的内容同步成本地可识别的数据。
 *
 * 目的不是再造一个"在线专区"，而是让原生的播放列表、歌曲、专辑、艺术家、我喜欢的歌曲
 * 这些页面直接看到在线内容：
 * - 在线曲目写进 `online_tracks`，主壳把它们和本地歌曲合并成同一份"歌曲库"；
 * - 每个网易云歌单写成本地播放列表（`netease-playlist-<id>`），播放列表页原样显示；
 * - 每日推荐、我喜欢的音乐、网盘音乐各占一个固定播放列表。
 *
 * 全部走本地数据库，界面层不需要知道数据来自哪里。
 */
internal object OnlineLibrarySync {
    const val SourceNetEase = "netease"

    const val DailyPlaylistId = "netease-daily"
    const val LikedPlaylistId = "netease-liked"
    const val CloudPlaylistId = "netease-cloud"
    private const val UserPlaylistPrefix = "netease-playlist-"

    private const val TrackSoftLimit = 4000

    @Volatile private var syncing = false

    /** 同步一次；并发调用会直接返回，避免重复拉取。 */
    suspend fun sync(context: Context) {
        if (!NetEaseSession.isLoggedIn) {
            return
        }
        if (syncing) {
            return
        }
        syncing = true
        try {
            withContext(Dispatchers.IO) { syncBlocking(context.applicationContext) }
        } finally {
            syncing = false
        }
    }

    private suspend fun syncBlocking(context: Context) {
        val database = PlaylistDatabase.getInstance(context)
        val trackDao = database.onlineTrackDao()
        val playlistDao = database.playlistDao()

        val collections = ArrayList<Collection>()

        // 每日推荐
        val daily = runCatching { NetEaseApi.dailySongs() }.getOrDefault(emptyList())
        if (daily.isNotEmpty()) {
            collections += Collection(DailyPlaylistId, "每日推荐", daily)
        }

        // 我创建的歌单 + 我喜欢的音乐
        val playlists = runCatching { NetEaseApi.myPlaylists() }.getOrDefault(emptyList())
        val likedPlaylist = playlists.firstOrNull { it.isLikedPlaylist }
        if (likedPlaylist != null) {
            val tracks =
                runCatching { NetEaseApi.playlistTracks(likedPlaylist.id) }.getOrDefault(emptyList())
            if (tracks.isNotEmpty()) {
                collections += Collection(LikedPlaylistId, "我喜欢的音乐", tracks)
            }
        }
        playlists
            .filter { it.isCreatedByMe && !it.isLikedPlaylist }
            .forEach { playlist ->
                val tracks =
                    runCatching { NetEaseApi.playlistTracks(playlist.id) }
                        .getOrDefault(emptyList())
                if (tracks.isNotEmpty()) {
                    collections +=
                        Collection(
                            playlistId = "$UserPlaylistPrefix${playlist.id}",
                            name = playlist.name,
                            songs = tracks,
                        )
                }
            }

        // 网盘音乐
        val cloud = runCatching { NetEaseApi.cloudSongs() }.getOrDefault(emptyList())
        if (cloud.isNotEmpty()) {
            collections += Collection(CloudPlaylistId, "网盘音乐", cloud)
        }

        if (collections.isEmpty()) {
            return
        }

        // 1. 曲目先落地，保证后面 playlist 里的 mediaId 一定能解析到元数据
        val now = System.currentTimeMillis()
        val known = LinkedHashMap<Long, NetEaseSong>()
        collections.forEach { collection ->
            collection.songs.forEach { song ->
                if (known.size < TrackSoftLimit) {
                    known[song.id] = song
                }
            }
        }
        trackDao.upsertAll(
            known.values.map { song ->
                OnlineTrackEntity(
                    mediaId = "$NetEaseMediaIdPrefix${song.id}",
                    songId = song.id,
                    name = song.name,
                    artist = song.artist,
                    album = song.album,
                    coverUrl = song.coverUrl,
                    durationMs = song.durationMs,
                    source = SourceNetEase,
                    updatedAt = now,
                )
            },
        )

        // 2. 歌单写成本地播放列表，内容整体替换（顺序跟随服务端）
        collections.forEach { collection ->
            val existing = playlistDao.getPlaylist(collection.playlistId)
            playlistDao.upsertPlaylist(
                PlaylistEntity(
                    playlistId = collection.playlistId,
                    name = collection.name,
                    createdAt = existing?.createdAt ?: now,
                    updatedAt = now,
                ),
            )
            playlistDao.clearPlaylistEntries(collection.playlistId)
            val entries =
                collection.songs
                    .distinctBy { it.id }
                    .mapIndexed { index, song ->
                        PlaylistEntryEntity(
                            playlistId = collection.playlistId,
                            mediaId = "$NetEaseMediaIdPrefix${song.id}",
                            sortOrder = index,
                            addedAt = now,
                        )
                    }
            if (entries.isNotEmpty()) {
                playlistDao.upsertPlaylistEntries(entries)
            }
        }
    }

    fun isManagedPlaylist(playlistId: String): Boolean {
        return playlistId == DailyPlaylistId ||
            playlistId == LikedPlaylistId ||
            playlistId == CloudPlaylistId ||
            playlistId.startsWith(UserPlaylistPrefix)
    }

    private data class Collection(
        val playlistId: String,
        val name: String,
        val songs: List<NetEaseSong>,
    )
}

/**
 * 把缓存的在线曲目还原成 MediaItem，供主壳合并进统一歌曲库。
 *
 * 媒体地址一律用 `netease://track/<id>`，真正播放时才由数据源解析器换成带签名的地址，
 * 这样队列里放几个小时也不会因为地址过期而 403。
 */
internal fun OnlineTrackEntity.toMediaItem(): MediaItem {
    val extras =
        Bundle().apply {
            putBoolean(NetEaseItemExtraKey, true)
            putLong(NetEaseSongIdExtraKey, songId)
        }
    val metadata =
        MediaMetadata.Builder()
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
        .setMediaId(mediaId)
        .setUri("$NetEaseStreamScheme://track/$songId")
        .setMediaMetadata(metadata)
        .build()
}
