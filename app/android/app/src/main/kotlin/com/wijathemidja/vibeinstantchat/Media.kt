package com.wijathemidja.vibeinstantchat

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.media.AudioAttributes
import android.media.ExifInterface
import android.media.MediaDataSource
import android.media.MediaMetadataRetriever
import android.media.MediaPlayer
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import kotlin.concurrent.thread
import kotlin.math.ceil
import kotlin.math.max

/** Prepares photos and plays videos without writing either to storage. */
class MediaBridge(messenger: BinaryMessenger, private val textures: TextureRegistry) {
    private val main = Handler(Looper.getMainLooper())
    private var player: MemoryPlayer? = null

    init {
        MethodChannel(messenger, "vibeinstantchat/media").setMethodCallHandler { call, result ->
            when (call.method) {
                "photo" -> thread {
                    val small = try {
                        shrink(call.arguments as ByteArray)
                    } catch (_: Exception) {
                        null
                    }
                    main.post { result.success(small) }
                }
                "frames" -> thread {
                    val out = try {
                        frames(call.arguments as ByteArray)
                    } catch (_: Exception) {
                        emptyList()
                    }
                    main.post { result.success(out) }
                }
                "play" -> {
                    player?.stop()
                    player = MemoryPlayer(call.arguments as ByteArray, textures, result)
                }
                "stop" -> {
                    stop()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    fun stop() {
        player?.stop()
        player = null
    }

    /**
     * Pictures from all through a video for the nudity check: 384 pixels
     * square, RGBA. Empty if the video cannot be read.
     */
    private fun frames(data: ByteArray): List<ByteArray> {
        val video = MediaMetadataRetriever()
        try {
            video.setDataSource(MemorySource(data))
            val length = video.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: 0
            // The camera stops at ten seconds. Anything longer was made by
            // something else, and is refused rather than checked in part.
            if (length !in 1..11_000) return emptyList()
            val ms = length
            val count = max(3, ceil(ms / 800.0).toInt())
            val out = (0 until count).mapNotNull { i ->
                // Not at fixed moments, which someone could avoid.
                val at = (i + Math.random()) * ms * 1000 / count
                video.getFrameAtTime(at.toLong(), MediaMetadataRetriever.OPTION_CLOSEST)?.let(::pixels)
            }
            // The sound can last a little longer than the picture.
            return if (out.size >= count - 1) out else emptyList()
        } finally {
            video.release()
            data.fill(0)
        }
    }

    private fun pixels(frame: Bitmap): ByteArray {
        val small = Bitmap.createScaledBitmap(frame, 384, 384, true).copy(Bitmap.Config.ARGB_8888, false)
        val out = ByteBuffer.allocate(384 * 384 * 4)
        small.copyPixelsToBuffer(out)
        return out.array()
    }

    /** Redraws the picture, which also leaves out where and how it was taken. */
    private fun shrink(data: ByteArray): ByteArray? {
        val degrees = when (
            ExifInterface(ByteArrayInputStream(data))
                .getAttributeInt(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL)
        ) {
            ExifInterface.ORIENTATION_ROTATE_90 -> 90f
            ExifInterface.ORIENTATION_ROTATE_180 -> 180f
            ExifInterface.ORIENTATION_ROTATE_270 -> 270f
            else -> 0f
        }
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(data, 0, data.size, bounds)
        val options = BitmapFactory.Options().apply {
            inSampleSize = 1
            while (max(bounds.outWidth, bounds.outHeight) / (inSampleSize * 2) >= 1600) inSampleSize *= 2
        }
        val full = BitmapFactory.decodeByteArray(data, 0, data.size, options) ?: return null
        for ((side, quality) in listOf(1600 to 70, 1600 to 50, 1200 to 50, 900 to 40)) {
            val scale = minOf(1f, side.toFloat() / max(full.width, full.height))
            val turned = Bitmap.createBitmap(
                full, 0, 0, full.width, full.height,
                Matrix().apply { postScale(scale, scale); postRotate(degrees) }, true,
            )
            val out = ByteArrayOutputStream()
            turned.compress(Bitmap.CompressFormat.JPEG, quality, out)
            if (out.size() <= 400 * 1024) return out.toByteArray()
        }
        return null
    }
}

/** Hands Android the bytes of a video from memory. */
private class MemorySource(private val data: ByteArray) : MediaDataSource() {
    override fun readAt(position: Long, buffer: ByteArray, offset: Int, size: Int): Int {
        if (position >= data.size) return -1
        val n = minOf(size, data.size - position.toInt())
        System.arraycopy(data, position.toInt(), buffer, offset, n)
        return n
    }

    override fun getSize() = data.size.toLong()
    override fun close() {}
}

private class MemoryPlayer(
    private val data: ByteArray,
    textures: TextureRegistry,
    private var ready: MethodChannel.Result?,
) {
    private val surface = textures.createSurfaceProducer()
    private val player = MediaPlayer()

    init {
        try {
            val meta = MediaMetadataRetriever()
            meta.setDataSource(MemorySource(data))
            fun number(key: Int) = meta.extractMetadata(key)?.toIntOrNull() ?: 0
            val width = number(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)
            val height = number(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)
            val turns = number(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION) / 90
            meta.release()
            require(width > 0 && height > 0)
            // Some versions of Android turn the picture upright by themselves.
            val upright = surface.handlesCropAndRotation()
            val swap = upright && turns % 2 == 1
            surface.setSize(width, height)
            player.setAudioAttributes(
                AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_MOVIE).build(),
            )
            player.setDataSource(MemorySource(data))
            player.setSurface(surface.surface)
            player.setOnPreparedListener {
                it.start()
                ready?.success(
                    mapOf(
                        "texture" to surface.id(),
                        "width" to (if (swap) height else width).toDouble(),
                        "height" to (if (swap) width else height).toDouble(),
                        "quarterTurns" to if (upright) 0 else turns,
                        "milliseconds" to it.duration,
                    ),
                )
                ready = null
            }
            player.setOnErrorListener { _, _, _ ->
                fail()
                true
            }
            player.prepareAsync()
        } catch (_: Exception) {
            fail()
        }
    }

    private fun fail() {
        ready?.error("unplayable", null, null)
        ready = null
    }

    fun stop() {
        fail()
        player.release()
        surface.release()
        data.fill(0)
    }
}
