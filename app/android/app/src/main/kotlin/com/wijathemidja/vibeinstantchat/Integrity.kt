package com.wijathemidja.vibeinstantchat

import android.content.Context
import android.content.pm.ApplicationInfo
import java.io.File

/**
 * Looks for signs of root or of code injected into vibeinstantchat. Whoever controls
 * the phone can defeat any such check; this stops ordinary tools. Custom
 * systems without root, such as GrapheneOS, are fine.
 */
object Integrity {
    private val rootFiles = listOf(
        "/system/bin/su", "/system/xbin/su", "/sbin/su", "/system/sbin/su", "/vendor/bin/su",
        "/su/bin/su", "/data/local/su", "/data/local/bin/su", "/data/local/xbin/su",
        "/system/app/Superuser.apk", "/sbin/.magisk", "/debug_ramdisk/.magisk", "/data/adb/magisk",
        "/data/adb/ksu", "/data/adb/ap", "/system/framework/XposedBridge.jar",
        "/data/local/tmp/frida-server",
    )
    private val hostileNames = listOf(
        "frida", "xposed", "lspd", "lsposed", "edxp", "substrate", "zygisk", "riru", "magisk", "gum-js",
    )

    fun problems(context: Context): List<String> {
        // Test builds run on emulators, which are rooted.
        if (BuildConfig.DEBUG) return emptyList()
        val found = mutableListOf<String>()
        rootFiles.firstOrNull { File(it).exists() }?.let { found += "root file $it" }
        foreignCode(context)?.let { found += "injected code $it" }
        if (tracer() != "0") found += "debugger attached"
        if (context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE != 0) found += "modified app"
        return found
    }

    /** Checks every file with runnable code in this app's memory. */
    private fun foreignCode(context: Context): String? = try {
        File("/proc/self/maps").useLines { lines ->
            lines.mapNotNull { line ->
                val parts = line.split(Regex("\\s+"), 6)
                val path = parts.getOrNull(5)?.trim().orEmpty()
                val low = path.lowercase()
                val bad = hostileNames.any { it in low.substringAfterLast('/') } ||
                    ('x' in parts[1] && (path.startsWith("/data/local/") || path.startsWith("/data/adb/") ||
                        path.startsWith("/sdcard/") || path.startsWith("/storage/")))
                if (bad && context.packageName !in path) path.substringAfterLast('/') else null
            }.firstOrNull()
        }
    } catch (_: Exception) {
        null
    }

    private fun tracer(): String = try {
        File("/proc/self/status").useLines { lines ->
            lines.firstOrNull { it.startsWith("TracerPid:") }?.substringAfter(':')?.trim() ?: "0"
        }
    } catch (_: Exception) {
        "0"
    }
}
