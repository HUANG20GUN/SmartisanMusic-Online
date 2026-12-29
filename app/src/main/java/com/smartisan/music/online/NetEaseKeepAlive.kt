package com.smartisan.music.online

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch

/**
 * 登录态保活。
 *
 * 应用进程存活期间定期调用 `/login/refresh`，服务端会重新签发 cookie 并写回本地，
 * 这样边听边放几小时也不会掉登录。播放服务与应用同进程，后台播放时同样有效。
 */
internal object NetEaseKeepAlive {
    private const val RefreshIntervalMillis = 15 * 60 * 1000L
    private const val FirstRefreshDelayMillis = 60 * 1000L

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private var job: Job? = null

    fun start() {
        if (job != null) {
            return
        }
        job = scope.launch {
            delay(FirstRefreshDelayMillis)
            while (isActive) {
                if (NetEaseSession.isConfigured && NetEaseSession.isLoggedIn) {
                    runCatching { NetEaseApi.refreshLogin() }
                }
                delay(RefreshIntervalMillis)
            }
        }
    }

    /** 扫码成功或手动恢复登录后立即续期一次。 */
    fun refreshSoon() {
        scope.launch {
            if (NetEaseSession.isConfigured && NetEaseSession.isLoggedIn) {
                runCatching { NetEaseApi.refreshLogin() }
            }
        }
    }
}
