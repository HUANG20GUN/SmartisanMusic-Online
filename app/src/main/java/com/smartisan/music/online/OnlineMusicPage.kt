package com.smartisan.music.online

import android.graphics.BitmapFactory
import android.util.Base64
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.text.BasicText
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.colorResource
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.media3.common.MediaItem
import com.smartisan.music.R
import com.smartisan.music.data.favorite.FavoriteSongsRepository
import com.smartisan.music.playback.LocalPlaybackController
import com.smartisan.music.playback.sendReplaceQueueAndPlayCommand
import com.smartisan.music.ui.components.SmartisanModal
import com.smartisan.music.ui.components.SmartisanTitleBar
import com.smartisan.music.ui.components.SmartisanTitleBarAction
import com.smartisan.music.ui.components.smartisanClick
import com.smartisan.music.ui.songs.SmartisanSongRow
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch

private val OnlineAccent = Color(0xFF9E2B25)
private val OnlineSecondaryText = Color(0xFF8A8A8A)
private val OnlineCardBackground = Color(0xFFF7F4EE)

private sealed interface OnlineSection {
    val title: String

    data object Daily : OnlineSection {
        override val title: String = "每日推荐"
    }

    data class Liked(val playlistId: Long, override val title: String) : OnlineSection

    data class Playlist(val playlistId: Long, override val title: String) : OnlineSection
}

/**
 * 网易云在线音乐页：扫码登录、每日推荐、我喜欢的音乐、创建的歌单。
 *
 * 页面只负责取数据和下命令；播放、后台、锁屏和队列全部复用原有的 Media3 链路。
 */
@Composable
internal fun OnlineMusicPage(
    active: Boolean,
    onClose: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val context = LocalContext.current
    val controller = LocalPlaybackController.current
    val scope = rememberCoroutineScope()
    val favoriteRepository =
        remember(context.applicationContext) {
            FavoriteSongsRepository.getInstance(context.applicationContext)
        }

    var apiBaseInput by remember { mutableStateOf(NetEaseSession.apiBase) }
    var configured by remember { mutableStateOf(NetEaseSession.isConfigured) }
    var loggedIn by remember { mutableStateOf(NetEaseSession.isLoggedIn) }
    var nickname by remember { mutableStateOf(NetEaseSession.nickname) }
    var qrBitmap by remember { mutableStateOf<ImageBitmap?>(null) }
    var qrHint by remember { mutableStateOf("正在获取登录二维码…") }
    var loginAttempt by remember { mutableIntStateOf(0) }
    var sessionChecked by remember { mutableStateOf(false) }
    var loading by remember { mutableStateOf(false) }
    var errorText by remember { mutableStateOf<String?>(null) }
    var statusText by remember { mutableStateOf<String?>(null) }
    var dailySongs by remember { mutableStateOf<List<NetEaseSong>>(emptyList()) }
    var playlists by remember { mutableStateOf<List<NetEasePlaylist>>(emptyList()) }
    var likedIds by remember { mutableStateOf<Set<Long>>(emptySet()) }
    var openedSection by remember { mutableStateOf<OnlineSection?>(null) }
    var sectionTracks by remember { mutableStateOf<List<NetEaseSong>>(emptyList()) }
    var sectionLoading by remember { mutableStateOf(false) }
    var actionSong by remember { mutableStateOf<NetEaseSong?>(null) }

    val likedPlaylist = playlists.firstOrNull { it.isLikedPlaylist }
    val createdPlaylists = playlists.filter { it.isCreatedByMe && !it.isLikedPlaylist }

    // 扫码登录：拿 key → 画二维码 → 每 3 秒轮询一次状态。
    LaunchedEffect(active, configured, loggedIn, loginAttempt) {
        if (!active || !configured || loggedIn) {
            return@LaunchedEffect
        }
        qrBitmap = null
        qrHint = "正在获取登录二维码…"
        val key =
            runCatching { NetEaseApi.qrKey() }.getOrElse {
                qrHint = "获取二维码失败：${it.message.orEmpty()}"
                return@LaunchedEffect
            }
        runCatching { NetEaseApi.qrImageBase64(key) }
            .getOrNull()
            ?.let { qrBitmap = decodeQrImage(it) }
        qrHint = "打开网易云音乐 App，扫一扫登录"
        while (true) {
            delay(3_000)
            val status = runCatching { NetEaseApi.qrCheck(key) }.getOrNull() ?: continue
            when (status) {
                NetEaseApi.QrExpired -> {
                    qrHint = "二维码已过期，点下方重新获取"
                    return@LaunchedEffect
                }
                NetEaseApi.QrWaiting -> qrHint = "打开网易云音乐 App，扫一扫登录"
                NetEaseApi.QrScanned -> qrHint = "已扫码，请在手机上确认登录"
                NetEaseApi.QrAuthorized -> {
                    qrHint = "登录成功"
                    NetEaseKeepAlive.refreshSoon()
                    sessionChecked = false
                    loggedIn = true
                    return@LaunchedEffect
                }
            }
        }
    }

    // 登录生效后校验会话并拉取数据，同时把红心状态与网易云对齐。
    LaunchedEffect(active, configured, loggedIn, sessionChecked) {
        if (!active || !configured || !loggedIn) {
            return@LaunchedEffect
        }
        loading = true
        errorText = null
        val valid = runCatching { NetEaseApi.loginStatus() }.getOrDefault(false)
        if (!valid) {
            NetEaseSession.clearLogin()
            loggedIn = false
            sessionChecked = true
            loading = false
            errorText = "登录已过期，请重新扫码"
            return@LaunchedEffect
        }
        nickname = NetEaseSession.nickname
        val fetchedPlaylists = runCatching { NetEaseApi.myPlaylists() }.getOrNull()
        val fetchedLiked = runCatching { NetEaseApi.likedIds() }.getOrDefault(emptySet())
        val fetchedDaily = runCatching { NetEaseApi.dailySongs() }.getOrNull()
        if (fetchedPlaylists == null) {
            errorText = "歌单加载失败，请检查接口地址是否可访问"
        }
        playlists = fetchedPlaylists.orEmpty()
        likedIds = fetchedLiked
        dailySongs = fetchedDaily.orEmpty()
        sessionChecked = true
        loading = false

        val remoteIds = fetchedLiked.map { "$NetEaseMediaIdPrefix$it" }.toSet()
        val localRemoteIds =
            runCatching { favoriteRepository.observeFavoriteIds().first() }
                .getOrDefault(emptySet())
                .filter { it.startsWith(NetEaseMediaIdPrefix) }
                .toSet()
        val toAdd = remoteIds - localRemoteIds
        val toRemove = localRemoteIds - remoteIds
        if (toAdd.isNotEmpty()) {
            favoriteRepository.addMissing(toAdd)
        }
        if (toRemove.isNotEmpty()) {
            favoriteRepository.removeAll(toRemove)
        }
    }

    fun openSection(section: OnlineSection) {
        openedSection = section
        sectionTracks = emptyList()
        sectionLoading = true
        errorText = null
        scope.launch {
            val songs =
                runCatching {
                    when (section) {
                        OnlineSection.Daily -> NetEaseApi.dailySongs()
                        is OnlineSection.Liked -> NetEaseApi.playlistTracks(section.playlistId)
                        is OnlineSection.Playlist -> NetEaseApi.playlistTracks(section.playlistId)
                    }
                }.getOrElse {
                    errorText = "歌曲加载失败：${it.message.orEmpty()}"
                    emptyList()
                }
            sectionTracks = songs
            sectionLoading = false
        }
    }

    fun playFrom(songs: List<NetEaseSong>, startIndex: Int) {
        val playbackController = controller ?: return
        if (songs.isEmpty()) {
            return
        }
        scope.launch {
            statusText = "正在获取播放地址…"
            val urls =
                runCatching { NetEaseApi.songUrls(songs.map { it.id }) }
                    .getOrDefault(emptyMap())
            val playable = songs.filter { urls.containsKey(it.id) }
            if (playable.isEmpty()) {
                statusText = "这些歌曲暂时都无法播放，可能是版权或会员限制"
                return@launch
            }
            playable.forEach { song ->
                urls[song.id]?.let { url -> NetEaseStreamResolver.remember(song.id, url) }
            }
            val startId = songs.getOrNull(startIndex)?.id
            val start = playable.indexOfFirst { it.id == startId }.coerceAtLeast(0)
            playbackController.sendReplaceQueueAndPlayCommand(
                mediaItems = playable.map { it.toMediaItem() },
                startIndex = start,
                shuffleModeEnabled = false,
            )
            val skipped = songs.size - playable.size
            statusText =
                if (skipped > 0) {
                    "已跳过 $skipped 首无版权或需会员的歌曲"
                } else {
                    null
                }
        }
    }

    fun toggleLike(song: NetEaseSong) {
        scope.launch {
            val target = song.id !in likedIds
            likedIds = if (target) likedIds + song.id else likedIds - song.id
            val mediaId = "$NetEaseMediaIdPrefix${song.id}"
            if (target) favoriteRepository.add(mediaId) else favoriteRepository.remove(mediaId)
            val ok = runCatching { NetEaseApi.like(song.id, target) }.getOrDefault(false)
            if (!ok) {
                likedIds = if (target) likedIds - song.id else likedIds + song.id
                if (target) {
                    favoriteRepository.remove(mediaId)
                } else {
                    favoriteRepository.add(mediaId)
                }
                statusText = "收藏失败，请确认登录状态是否有效"
            }
        }
    }

    Column(modifier.fillMaxSize().background(colorResource(R.color.page_background))) {
        SmartisanTitleBar(
            title = openedSection?.title ?: "在线音乐",
            navigationIcon =
                SmartisanTitleBarAction(
                    iconRes = R.drawable.standard_icon_back_selector,
                    contentDescription = "返回",
                    onClick = {
                        if (openedSection != null) {
                            openedSection = null
                            sectionTracks = emptyList()
                        } else {
                            onClose()
                        }
                    },
                ),
            actions =
                buildList {
                    if (openedSection == null && configured && loggedIn) {
                        add(
                            SmartisanTitleBarAction(
                                iconRes = R.drawable.standard_icon_refresh_selector,
                                contentDescription = "刷新",
                                onClick = { sessionChecked = false },
                            )
                        )
                    }
                },
        )
        Box(Modifier.fillMaxWidth().weight(1f)) {
            when {
                !configured ->
                    ApiAddressPanel(
                        value = apiBaseInput,
                        onValueChange = { apiBaseInput = it },
                        onSave = {
                            NetEaseSession.apiBase = apiBaseInput
                            configured = NetEaseSession.isConfigured
                            sessionChecked = false
                        },
                    )
                !loggedIn ->
                    QrLoginPanel(
                        qrBitmap = qrBitmap,
                        hint = qrHint,
                        errorText = errorText,
                        onReload = { loginAttempt += 1 },
                    )
                openedSection == null ->
                    OnlineRootList(
                        nickname = nickname.ifBlank { "网易云账号" },
                        loading = loading,
                        dailyCount = dailySongs.size,
                        likedTrackCount = likedPlaylist?.trackCount ?: likedIds.size,
                        playlists = createdPlaylists,
                        errorText = errorText,
                        onOpenDaily = { openSection(OnlineSection.Daily) },
                        onOpenLiked = {
                            val playlist = likedPlaylist
                            if (playlist != null) {
                                openSection(OnlineSection.Liked(playlist.id, "我喜欢的音乐"))
                            } else {
                                statusText = "还没有获取到「我喜欢的音乐」歌单"
                            }
                        },
                        onOpenPlaylist = { playlist ->
                            openSection(
                                OnlineSection.Playlist(playlist.id, playlist.name)
                            )
                        },
                        onLogout = {
                            NetEaseSession.clearLogin()
                            loggedIn = false
                            sessionChecked = false
                            playlists = emptyList()
                            dailySongs = emptyList()
                            likedIds = emptySet()
                            qrBitmap = null
                        },
                    )
                else ->
                    OnlineTrackList(
                        tracks = sectionTracks,
                        likedIds = likedIds,
                        loading = sectionLoading,
                        errorText = errorText,
                        onPlay = { index -> playFrom(sectionTracks, index) },
                        onPlayAll = {
                            if (sectionTracks.isNotEmpty()) {
                                playFrom(sectionTracks, 0)
                            }
                        },
                        onToggleLike = { toggleLike(it) },
                        onMore = { actionSong = it },
                    )
            }
        }
        statusText?.let { text ->
            StatusBar(text = text, onDismiss = { statusText = null })
        }
    }

    actionSong?.let { song ->
        val liked = song.id in likedIds
        SmartisanModal(onDismiss = { actionSong = null }, bottom = true) {
            Column(
                Modifier.fillMaxWidth().background(OnlineCardBackground)
            ) {
                OnlineMenuRow(
                    text = if (liked) "取消收藏" else "收藏到我喜欢的音乐",
                    onClick = {
                        actionSong = null
                        toggleLike(song)
                    },
                )
                OnlineMenuRow(
                    text = "添加到播放队列",
                    onClick = {
                        actionSong = null
                        controller?.addMediaItem(song.toMediaItem())
                        statusText = "已加入播放队列"
                    },
                )
                OnlineMenuRow(text = "取消", onClick = { actionSong = null })
            }
        }
    }
}

@Composable
private fun ApiAddressPanel(
    value: String,
    onValueChange: (String) -> Unit,
    onSave: () -> Unit,
) {
    Column(
        Modifier.fillMaxSize().padding(horizontal = 28.dp, vertical = 40.dp),
        verticalArrangement = Arrangement.Top,
    ) {
        BasicText(
            text = "网易云接口地址",
            style = TextStyle(fontSize = 18.sp, fontWeight = FontWeight.Medium, color = Color.Black),
        )
        Spacer(Modifier.height(10.dp))
        BasicText(
            text = "在线功能需要一个本地运行的 NeteaseCloudMusicApi 服务。\n" +
                "在电脑上运行 node app.js 后，把地址和端口填在这里，例如\n" +
                "http://192.168.1.10:3000，手机与电脑需在同一网络。",
            style = TextStyle(fontSize = 14.sp, color = OnlineSecondaryText),
        )
        Spacer(Modifier.height(24.dp))
        BasicTextField(
            value = value,
            onValueChange = onValueChange,
            singleLine = true,
            textStyle = TextStyle(fontSize = 16.sp, color = Color.Black),
            modifier =
                Modifier.fillMaxWidth()
                    .background(Color.White)
                    .padding(horizontal = 14.dp, vertical = 12.dp),
        )
        Spacer(Modifier.height(24.dp))
        Box(
            Modifier.fillMaxWidth()
                .background(OnlineAccent)
                .clickable(onClick = onSave)
                .padding(vertical = 14.dp),
            contentAlignment = Alignment.Center,
        ) {
            BasicText(
                text = "保存并连接",
                style = TextStyle(fontSize = 16.sp, color = Color.White),
            )
        }
    }
}

@Composable
private fun QrLoginPanel(
    qrBitmap: ImageBitmap?,
    hint: String,
    errorText: String?,
    onReload: () -> Unit,
) {
    Column(
        Modifier.fillMaxSize().padding(horizontal = 32.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.Center,
    ) {
        BasicText(
            text = "登录网易云音乐",
            style = TextStyle(fontSize = 20.sp, fontWeight = FontWeight.Medium, color = Color.Black),
        )
        Spacer(Modifier.height(18.dp))
        Box(
            Modifier.size(220.dp).background(Color.White),
            contentAlignment = Alignment.Center,
        ) {
            val bitmap = qrBitmap
            if (bitmap != null) {
                Image(
                    bitmap = bitmap,
                    contentDescription = "登录二维码",
                    modifier = Modifier.size(200.dp),
                )
            } else {
                BasicText(
                    text = "二维码加载中",
                    style = TextStyle(fontSize = 14.sp, color = OnlineSecondaryText),
                )
            }
        }
        Spacer(Modifier.height(16.dp))
        BasicText(
            text = hint,
            style = TextStyle(fontSize = 15.sp, color = Color.Black),
        )
        errorText?.let { text ->
            Spacer(Modifier.height(8.dp))
            BasicText(text = text, style = TextStyle(fontSize = 13.sp, color = OnlineAccent))
        }
        Spacer(Modifier.height(22.dp))
        Box(
            Modifier.clickable(onClick = onReload).padding(horizontal = 20.dp, vertical = 10.dp)
        ) {
            BasicText(
                text = "重新获取二维码",
                style = TextStyle(fontSize = 15.sp, color = OnlineAccent),
            )
        }
    }
}

@Composable
private fun OnlineRootList(
    nickname: String,
    loading: Boolean,
    dailyCount: Int,
    likedTrackCount: Int,
    playlists: List<NetEasePlaylist>,
    errorText: String?,
    onOpenDaily: () -> Unit,
    onOpenLiked: () -> Unit,
    onOpenPlaylist: (NetEasePlaylist) -> Unit,
    onLogout: () -> Unit,
) {
    LazyColumn(Modifier.fillMaxSize()) {
        item {
            Row(
                Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 16.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                BasicText(
                    text = nickname,
                    style =
                        TextStyle(
                            fontSize = 17.sp,
                            fontWeight = FontWeight.Medium,
                            color = Color.Black,
                        ),
                    modifier = Modifier.weight(1f),
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                Box(
                    Modifier.clickable(onClick = onLogout)
                        .padding(horizontal = 8.dp, vertical = 4.dp)
                ) {
                    BasicText(
                        text = "退出登录",
                        style = TextStyle(fontSize = 13.sp, color = OnlineSecondaryText),
                    )
                }
            }
        }
        errorText?.let { text ->
            item {
                BasicText(
                    text = text,
                    style = TextStyle(fontSize = 13.sp, color = OnlineAccent),
                    modifier = Modifier.padding(horizontal = 20.dp, vertical = 8.dp),
                )
            }
        }
        item {
            OnlineEntryRow(
                title = "每日推荐",
                subtitle =
                    if (loading) "正在加载…" else "每天更新 · $dailyCount 首",
                onClick = onOpenDaily,
            )
        }
        item {
            OnlineEntryRow(
                title = "我喜欢的音乐",
                subtitle = "共 $likedTrackCount 首",
                onClick = onOpenLiked,
            )
        }
        item { OnlineSectionHeader(text = "创建的歌单") }
        if (playlists.isEmpty()) {
            item {
                BasicText(
                    text = if (loading) "正在加载…" else "暂无创建的歌单",
                    style = TextStyle(fontSize = 14.sp, color = OnlineSecondaryText),
                    modifier = Modifier.padding(horizontal = 20.dp, vertical = 14.dp),
                )
            }
        }
        itemsIndexed(playlists, key = { _, playlist -> playlist.id }) { _, playlist ->
            OnlineEntryRow(
                title = playlist.name,
                subtitle = "${playlist.trackCount} 首",
                onClick = { onOpenPlaylist(playlist) },
            )
        }
    }
}

@Composable
private fun OnlineTrackList(
    tracks: List<NetEaseSong>,
    likedIds: Set<Long>,
    loading: Boolean,
    errorText: String?,
    onPlay: (Int) -> Unit,
    onPlayAll: () -> Unit,
    onToggleLike: (NetEaseSong) -> Unit,
    onMore: (NetEaseSong) -> Unit,
) {
    val mediaItems = remember(tracks) { tracks.map { it.toMediaItem() } }
    LazyColumn(Modifier.fillMaxSize()) {
        item {
            Row(
                Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 12.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                BasicText(
                    text = if (loading) "正在加载…" else "共 ${tracks.size} 首",
                    style = TextStyle(fontSize = 13.sp, color = OnlineSecondaryText),
                    modifier = Modifier.weight(1f),
                )
                if (tracks.isNotEmpty()) {
                    Box(
                        Modifier.clickable(onClick = onPlayAll)
                            .padding(horizontal = 10.dp, vertical = 4.dp)
                    ) {
                        BasicText(
                            text = "全部播放",
                            style = TextStyle(fontSize = 14.sp, color = OnlineAccent),
                        )
                    }
                }
            }
        }
        errorText?.let { text ->
            item {
                BasicText(
                    text = text,
                    style = TextStyle(fontSize = 13.sp, color = OnlineAccent),
                    modifier = Modifier.padding(horizontal = 20.dp, vertical = 8.dp),
                )
            }
        }
        itemsIndexed(mediaItems, key = { _, item -> item.mediaId }) { index, item ->
            val song = tracks.getOrNull(index)
            SmartisanSongRow(
                item = item,
                onClick = { onPlay(index) },
                onMoreClick = { song?.let(onMore) },
                durationText = song?.durationText(),
                subtitle = if (song != null && song.id in likedIds) "已收藏" else null,
            )
        }
    }
}

@Composable
private fun OnlineSectionHeader(text: String) {
    BasicText(
        text = text,
        style = TextStyle(fontSize = 13.sp, color = OnlineSecondaryText),
        modifier = Modifier.padding(start = 20.dp, top = 18.dp, bottom = 6.dp),
    )
}

@Composable
private fun OnlineEntryRow(
    title: String,
    subtitle: String,
    onClick: () -> Unit,
) {
    Row(
        Modifier.fillMaxWidth()
            .clickable(onClick = smartisanClick(onClick))
            .padding(horizontal = 20.dp, vertical = 14.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f)) {
            BasicText(
                text = title,
                style = TextStyle(fontSize = 16.sp, color = Color.Black),
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            Spacer(Modifier.height(3.dp))
            BasicText(
                text = subtitle,
                style = TextStyle(fontSize = 12.sp, color = OnlineSecondaryText),
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
        BasicText(
            text = "›",
            style = TextStyle(fontSize = 18.sp, color = Color(0xFFBFBFBF)),
        )
    }
}

@Composable
private fun OnlineMenuRow(text: String, onClick: () -> Unit) {
    Box(
        Modifier.fillMaxWidth()
            .clickable(onClick = smartisanClick(onClick))
            .padding(horizontal = 20.dp, vertical = 16.dp)
    ) {
        BasicText(text = text, style = TextStyle(fontSize = 16.sp, color = Color.Black))
    }
}

@Composable
private fun StatusBar(text: String, onDismiss: () -> Unit) {
    Row(
        Modifier.fillMaxWidth()
            .background(OnlineCardBackground)
            .padding(horizontal = 20.dp, vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        BasicText(
            text = text,
            style = TextStyle(fontSize = 13.sp, color = Color.Black),
            modifier = Modifier.weight(1f),
        )
        Box(Modifier.clickable(onClick = onDismiss).padding(horizontal = 6.dp)) {
            BasicText(text = "×", style = TextStyle(fontSize = 16.sp, color = OnlineSecondaryText))
        }
    }
}

private fun decodeQrImage(raw: String): ImageBitmap? {
    val payload = raw.substringAfter("base64,", raw)
    return runCatching {
        val bytes = Base64.decode(payload, Base64.DEFAULT)
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size)?.asImageBitmap()
    }.getOrNull()
}


