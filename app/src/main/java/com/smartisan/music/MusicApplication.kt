package com.smartisan.music

import android.app.Application
import com.smartisan.music.data.playlist.PlaylistRepository
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import com.smartisan.music.online.NetEaseKeepAlive
import com.smartisan.music.online.NetEaseSession

class MusicApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        NetEaseSession.init(this)
        NetEaseKeepAlive.start()
        // 一次性清理上一版同步进来的网易云歌单残留，幂等，没有残留时无副作用
        CoroutineScope(SupervisorJob() + Dispatchers.IO).launch {
            runCatching {
                PlaylistRepository.getInstance(this@MusicApplication)
                    .purgeSyncedOnlinePlaylists()
            }
        }
    }
}
