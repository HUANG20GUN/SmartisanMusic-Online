package com.smartisan.music.online

import androidx.activity.compose.BackHandler
import android.graphics.Bitmap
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
import androidx.compose.foundation.layout.width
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
import com.google.zxing.BarcodeFormat
import com.google.zxing.qrcode.QRCodeWriter
import com.smartisan.music.R
import com.smartisan.music.data.favorite.FavoriteSongsRepository
import com.smartisan.music.playback.LocalPlaybackController
import com.smartisan.music.playback.sendReplaceQueueAndPlayCommand
import com.smartisan.music.ui.components.SmartisanModal
import com.smartisan.music.ui.components.SmartisanTitleBar
import com.smartisan.music.ui.components.SmartisanTitleBarAction
import com.smartisan.music.ui.components.smartisanClick
import com.smartisan.music.ui.songs.SmartisanSongRow
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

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
    showRootBack: Boolean = true,
    modifier: Modifier = Modifier,
) {
    val context = LocalContext.current
    val controller = LocalPlaybackController.current
    val scope = rememberCoroutineScope()
    val favoriteRepository =
        remember(context.applicationContext) {
            FavoriteSongsRepository.getInstance(context.applicationContext)
        }

    var loggedIn by remember { mutableStateOf(NetEaseSession.isLoggedIn) }
    var nickname by remember { mutableStateOf(NetEaseSession.nickname) }
    var loginMode by remember { mutableIntStateOf(0) }
    var phoneInput by remember { mutableStateOf("") }
    var captchaInput by remember { mutableStateOf("") }
    var captchaCooldown by remember { mutableIntStateOf(0) }
    var sendingCaptcha by remember { mutableStateOf(false) }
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

    // 扫码登录：向网易云申请 unikey，二维码在本机绘制，每 3 秒轮询一次状态。
    LaunchedEffect(active, loggedIn, loginAttempt, loginMode) {
        if (!active || loggedIn || loginMode != 0) {
            return@LaunchedEffect
        }
        qrBitmap = null
        qrHint = "正在向网易云申请登录二维码…"
        val key =
            runCatching { NetEaseApi.qrKey() }.getOrElse {
                qrHint = "获取二维码失败：${it.message.orEmpty()}"
                return@LaunchedEffect
            }
        qrBitmap =
            withContext(Dispatchers.Default) {
                buildQrBitmap("https://music.163.com/login?codekey=$key")
            }
        qrHint = "打开网易云音乐 App，扫一扫登录"
        var failures = 0
        while (true) {
            delay(3_000)
            val status = runCatching { NetEaseApi.qrCheck(key) }.getOrNull()
            if (status == null) {
                failures += 1
                if (failures >= 5) {
                    qrHint = "网络异常，二维码已停止轮询，请点下方重新获取"
                    return@LaunchedEffect
                }
                continue
            }
            failures = 0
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
    LaunchedEffect(active, loggedIn, sessionChecked) {
        if (!active || !loggedIn) {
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

        // 把歌单与曲目同步到本地库，播放列表/歌曲/专辑等原生页面随之可见。
        // 后台执行，不阻塞当前页面的列表加载。

        val fetchedPlaylists = runCatching { NetEaseApi.myPlaylists() }.getOrNull()
        val fetchedLiked = runCatching { NetEaseApi.likedIds() }.getOrDefault(emptySet())
        val fetchedDaily = runCatching { NetEaseApi.dailySongs() }.getOrNull()
        if (fetchedPlaylists == null) {
            errorText = "歌单加载失败，请检查网络后重试"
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

    // 验证码倒计时，到期自动归零
    LaunchedEffect(captchaCooldown) {
        if (captchaCooldown > 0) {
            delay(1_000)
            captchaCooldown -= 1
        }
    }

    fun requestCaptcha() {
        val phone = phoneInput.trim()
        if (phone.length < 11) {
            errorText = "请先填写 11 位手机号"
            return
        }
        if (sendingCaptcha || captchaCooldown > 0) {
            return
        }
        sendingCaptcha = true
        errorText = null
        scope.launch {
            val ok = runCatching { NetEaseApi.sendCaptcha(phone) }.getOrDefault(false)
            sendingCaptcha = false
            if (ok) {
                captchaCooldown = 60
                statusText = "验证码已发送，请查收短信"
            } else {
                errorText = "验证码发送失败：网易云风控拦截，建议改用扫码登录"
            }
        }
    }

    fun loginWithCaptcha() {
        val phone = phoneInput.trim()
        val code = captchaInput.trim()
        if (phone.length < 11 || code.length < 4) {
            errorText = "请填写手机号与收到的验证码"
            return
        }
        errorText = null
        scope.launch {
            statusText = "正在登录…"
            val ok =
                runCatching { NetEaseApi.loginByCaptcha(phone, code) }.getOrDefault(false)
            statusText = null
            if (ok) {
                NetEaseKeepAlive.refreshSoon()
                sessionChecked = false
                loggedIn = true
            } else {
                errorText = "登录失败：验证码不正确或网易云风控拦截，建议改用扫码登录"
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

    // 二级（歌单/每日推荐）按系统返回回上一层；作为底栏一级页时根页不拦截，交给系统
    BackHandler(enabled = openedSection != null || showRootBack) {
        if (openedSection != null) {
            openedSection = null
            sectionTracks = emptyList()
        } else {
            onClose()
        }
    }

    Column(modifier.fillMaxSize().background(colorResource(R.color.page_background))) {
        SmartisanTitleBar(
            title = openedSection?.title ?: "在线音乐",
            navigationIcon =
                if (openedSection != null || showRootBack) {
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
                    )
                } else {
                    null
                },
            actions =
                buildList {
                    if (openedSection == null && loggedIn) {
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
                !loggedIn ->
                    LoginPanel(
                        mode = loginMode,
                        onModeChange = { loginMode = it },
                        qrBitmap = qrBitmap,
                        hint = qrHint,
                        errorText = errorText,
                        onReload = { loginAttempt += 1 },
                        phone = phoneInput,
                        onPhoneChange = { phoneInput = it.filter(Char::isDigit).take(11) },
                        captcha = captchaInput,
                        onCaptchaChange = { captchaInput = it.filter(Char::isDigit).take(6) },
                        cooldown = captchaCooldown,
                        sending = sendingCaptcha,
                        onSendCaptcha = { requestCaptcha() },
                        onLoginByCaptcha = { loginWithCaptcha() },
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
private fun LoginPanel(
    mode: Int,
    onModeChange: (Int) -> Unit,
    qrBitmap: ImageBitmap?,
    hint: String,
    errorText: String?,
    onReload: () -> Unit,
    phone: String,
    onPhoneChange: (String) -> Unit,
    captcha: String,
    onCaptchaChange: (String) -> Unit,
    cooldown: Int,
    sending: Boolean,
    onSendCaptcha: () -> Unit,
    onLoginByCaptcha: () -> Unit,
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
        Spacer(Modifier.height(6.dp))
        BasicText(
            text = "应用内直连网易云，不需要电脑，也不用填接口地址",
            style = TextStyle(fontSize = 13.sp, color = OnlineSecondaryText),
        )
        Spacer(Modifier.height(22.dp))
        Row {
            LoginModeTab(text = "扫码登录", selected = mode == 0) { onModeChange(0) }
            Spacer(Modifier.width(30.dp))
            LoginModeTab(text = "短信登录", selected = mode == 1) { onModeChange(1) }
        }
        Spacer(Modifier.height(22.dp))
        if (mode == 0) {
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
            BasicText(text = hint, style = TextStyle(fontSize = 15.sp, color = Color.Black))
            errorText?.let { text ->
                Spacer(Modifier.height(8.dp))
                BasicText(text = text, style = TextStyle(fontSize = 13.sp, color = OnlineAccent))
            }
            Spacer(Modifier.height(20.dp))
            Box(
                Modifier.clickable(onClick = onReload)
                    .padding(horizontal = 20.dp, vertical = 10.dp)
            ) {
                BasicText(
                    text = "重新获取二维码",
                    style = TextStyle(fontSize = 15.sp, color = OnlineAccent),
                )
            }
        } else {
            BasicTextField(
                value = phone,
                onValueChange = onPhoneChange,
                singleLine = true,
                textStyle = TextStyle(fontSize = 16.sp, color = Color.Black),
                modifier =
                    Modifier.fillMaxWidth()
                        .background(Color.White)
                        .padding(horizontal = 14.dp, vertical = 12.dp),
            )
            Spacer(Modifier.height(12.dp))
            Row(verticalAlignment = Alignment.CenterVertically) {
                BasicTextField(
                    value = captcha,
                    onValueChange = onCaptchaChange,
                    singleLine = true,
                    textStyle = TextStyle(fontSize = 16.sp, color = Color.Black),
                    modifier =
                        Modifier.weight(1f)
                            .background(Color.White)
                            .padding(horizontal = 14.dp, vertical = 12.dp),
                )
                Spacer(Modifier.width(10.dp))
                val blocked = cooldown > 0 || sending
                Box(
                    Modifier.background(if (blocked) Color(0xFFEDE8E0) else Color.White)
                        .clickable(enabled = !blocked, onClick = onSendCaptcha)
                        .padding(horizontal = 14.dp, vertical = 12.dp)
                ) {
                    BasicText(
                        text =
                            when {
                                sending -> "发送中"
                                cooldown > 0 -> "${cooldown}s"
                                else -> "发送验证码"
                            },
                        style =
                            TextStyle(
                                fontSize = 14.sp,
                                color = if (blocked) OnlineSecondaryText else OnlineAccent,
                            ),
                    )
                }
            }
            Spacer(Modifier.height(18.dp))
            Box(
                Modifier.fillMaxWidth()
                    .background(OnlineAccent)
                    .clickable(onClick = onLoginByCaptcha)
                    .padding(vertical = 14.dp),
                contentAlignment = Alignment.Center,
            ) {
                BasicText(text = "登录", style = TextStyle(fontSize = 16.sp, color = Color.White))
            }
            errorText?.let { text ->
                Spacer(Modifier.height(10.dp))
                BasicText(text = text, style = TextStyle(fontSize = 13.sp, color = OnlineAccent))
            }
            Spacer(Modifier.height(10.dp))
            BasicText(
                text = "短信登录偶尔会被网易云风控拦下，扫码登录更稳",
                style = TextStyle(fontSize = 12.sp, color = OnlineSecondaryText),
            )
        }
    }
}

@Composable
private fun LoginModeTab(text: String, selected: Boolean, onClick: () -> Unit) {
    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        modifier = Modifier.clickable(onClick = onClick).padding(vertical = 4.dp),
    ) {
        BasicText(
            text = text,
            style =
                TextStyle(
                    fontSize = 15.sp,
                    fontWeight = if (selected) FontWeight.Medium else FontWeight.Normal,
                    color = if (selected) OnlineAccent else OnlineSecondaryText,
                ),
        )
        Spacer(Modifier.height(4.dp))
        Box(
            Modifier.width(44.dp)
                .height(2.dp)
                .background(if (selected) OnlineAccent else Color.Transparent)
        )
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

private fun buildQrBitmap(content: String): ImageBitmap? {
    return runCatching {
        val size = 512
        val matrix = QRCodeWriter().encode(content, BarcodeFormat.QR_CODE, size, size)
        val pixels = IntArray(size * size)
        val black = 0xFF000000.toInt()
        val white = 0xFFFFFFFF.toInt()
        for (y in 0 until size) {
            val rowStart = y * size
            for (x in 0 until size) {
                pixels[rowStart + x] = if (matrix[x, y]) black else white
            }
        }
        val bitmap = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
        bitmap.setPixels(pixels, 0, size, 0, 0, size, size)
        bitmap.asImageBitmap()
    }.getOrNull()
}


