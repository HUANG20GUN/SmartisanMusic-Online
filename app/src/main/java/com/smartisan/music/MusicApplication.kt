package com.smartisan.music

import android.app.Application
import com.smartisan.music.online.NetEaseKeepAlive
import com.smartisan.music.online.NetEaseSession

class MusicApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        NetEaseSession.init(this)
        NetEaseKeepAlive.start()
    }
}
