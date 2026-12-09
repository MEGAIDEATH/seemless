package com.seemless.desktop.service

import com.sun.jna.platform.win32.User32
import com.sun.jna.platform.win32.WinUser

/**
 * Windows: the keyboard's media keys (play/pause, next, previous, stop) work while Seemless is in
 * the background or the tray, through system-wide hotkeys. (Seemless does not appear in the
 * Windows media overlay; that would need the WinRT media session, which this build does not use.)
 */
class WindowsMediaKeys private constructor(@Suppress("unused") private val thread: Thread) {
    companion object {
        private const val WM_HOTKEY = 0x0312
        private val KEYS = mapOf(1 to 0xB3, 2 to 0xB0, 3 to 0xB1, 4 to 0xB2) // play/pause, next, previous, stop

        fun start(playPause: () -> Unit, next: () -> Unit, previous: () -> Unit, stop: () -> Unit): WindowsMediaKeys? {
            if (!System.getProperty("os.name").lowercase().contains("windows")) return null
            val t = Thread({
                runCatching {
                    val u = User32.INSTANCE
                    // hotkeys belong to the thread that registers them and arrive in its message queue
                    val ok = KEYS.filter { (id, vk) -> u.RegisterHotKey(null, id, 0, vk) }.keys
                    val msg = WinUser.MSG()
                    while (u.GetMessage(msg, null, 0, 0) > 0) {
                        if (msg.message == WM_HOTKEY) when (msg.wParam.toInt()) {
                            1 -> playPause(); 2 -> next(); 3 -> previous(); 4 -> stop()
                        }
                    }
                    ok.forEach { u.UnregisterHotKey(null, it) }
                }
            }, "SeemlessMediaKeys").apply { isDaemon = true; start() }
            return WindowsMediaKeys(t)
        }
    }
    // the hotkeys are released by Windows when the process ends
}
