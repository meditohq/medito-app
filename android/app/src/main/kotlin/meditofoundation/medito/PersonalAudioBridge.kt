package meditofoundation.medito

import android.content.Context
import android.net.Uri
import android.provider.OpenableColumns
import androidx.activity.result.ActivityResultLauncher
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.io.FileOutputStream

/**
 * Native bridge for picking a personal audio file via Android's Storage Access
 * Framework (`OpenDocument`) and streaming a private copy into
 * `noBackupFilesDir/personal_audio`.
 *
 * Requires no broad storage permissions and excludes personal audio from
 * Android Auto Backup by storing files in `noBackupFilesDir`.
 */
class PersonalAudioBridge(
    private val context: Context,
    private val scope: CoroutineScope,
) : MethodChannel.MethodCallHandler {

    companion object {
        const val CHANNEL_NAME = "medito.app/personal_audio"
        private const val DIR_NAME = "personal_audio"
        private const val COPY_BUFFER_BYTES = 64 * 1024
    }

    private data class PendingPick(
        val targetBasePath: String,
        val allowedExtensions: Set<String>,
        val maxBytes: Long,
        val result: MethodChannel.Result,
    )

    private var launcher: ActivityResultLauncher<Array<String>>? = null
    private var pendingPick: PendingPick? = null

    fun attachLauncher(launcher: ActivityResultLauncher<Array<String>>) {
        this.launcher = launcher
    }

    fun register(messenger: BinaryMessenger) {
        MethodChannel(messenger, CHANNEL_NAME).setMethodCallHandler(this)
    }

    fun onHostDestroyed() {
        val pending = pendingPick ?: return
        pendingPick = null
        try {
            pending.result.error("copy_failed", "Import interrupted", null)
        } catch (_: Exception) {
            // Engine already detached.
        }
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "getStorageDirectory" -> {
                try {
                    val dir = File(context.noBackupFilesDir, DIR_NAME)
                    if (!dir.exists() && !dir.mkdirs()) {
                        result.error("storage_unavailable", "Unable to create storage directory", null)
                        return
                    }
                    result.success(dir.absolutePath)
                } catch (_: Exception) {
                    result.error("storage_unavailable", "Storage unavailable", null)
                }
            }
            "pickAndStageAudio" -> {
                val activeLauncher = launcher
                if (activeLauncher == null) {
                    result.error("storage_unavailable", "Document picker unavailable", null)
                    return
                }
                if (pendingPick != null) {
                    result.error("copy_failed", "Another import is already in progress", null)
                    return
                }
                val targetBasePath = call.argument<String>("targetBasePath")
                val allowedRaw = call.argument<List<String>>("allowedExtensions") ?: emptyList()
                val maxBytes = (call.argument<Number>("maxBytes")?.toLong()) ?: (250L * 1024L * 1024L)
                if (targetBasePath.isNullOrBlank()) {
                    result.error("copy_failed", "Invalid target path", null)
                    return
                }
                val allowed = allowedRaw.map { it.lowercase() }.toSet()
                pendingPick = PendingPick(targetBasePath, allowed, maxBytes, result)
                try {
                    activeLauncher.launch(arrayOf("audio/*"))
                } catch (_: Exception) {
                    pendingPick = null
                    result.error("copy_failed", "Unable to open audio picker", null)
                }
            }
            else -> result.notImplemented()
        }
    }

    fun onDocumentPicked(uri: Uri?) {
        val pending = pendingPick ?: return
        pendingPick = null
        if (uri == null) {
            pending.result.success(null)
            return
        }

        scope.launch(Dispatchers.IO) {
            var stagedFile: File? = null
            try {
                val displayName = queryDisplayName(uri) ?: ""
                val extension = resolveAllowedExtension(uri, displayName, pending.allowedExtensions)
                if (extension == null) {
                    withContext(NonCancellable + Dispatchers.Main.immediate) {
                        pending.result.error("unsupported_format", "Unsupported audio format", null)
                    }
                    return@launch
                }

                val baseDir = File(context.noBackupFilesDir, DIR_NAME).apply { mkdirs() }
                val target = File("${pending.targetBasePath}.part.$extension")
                val canonicalBase = baseDir.canonicalPath
                val canonicalTarget = target.canonicalPath
                if (!canonicalTarget.startsWith("$canonicalBase${File.separator}")) {
                    withContext(NonCancellable + Dispatchers.Main.immediate) {
                        pending.result.error("copy_failed", "Invalid staging path", null)
                    }
                    return@launch
                }
                target.parentFile?.mkdirs()
                stagedFile = target

                val input = context.contentResolver.openInputStream(uri)
                if (input == null) {
                    withContext(NonCancellable + Dispatchers.Main.immediate) {
                        pending.result.error("copy_failed", "Unable to open selected file", null)
                    }
                    return@launch
                }

                var totalBytes = 0L
                input.use { src ->
                    FileOutputStream(target).use { dst ->
                        val buffer = ByteArray(COPY_BUFFER_BYTES)
                        while (true) {
                            val read = src.read(buffer)
                            if (read <= 0) break
                            totalBytes += read
                            if (totalBytes > pending.maxBytes) {
                                target.delete()
                                withContext(NonCancellable + Dispatchers.Main.immediate) {
                                    pending.result.error("file_too_large", "Audio file exceeds size limit", null)
                                }
                                return@launch
                            }
                            dst.write(buffer, 0, read)
                        }
                        dst.fd.sync()
                    }
                }

                withContext(NonCancellable + Dispatchers.Main.immediate) {
                    pending.result.success(
                        mapOf(
                            "stagedPath" to target.absolutePath,
                            "displayName" to displayName,
                            "extension" to extension,
                        )
                    )
                }
            } catch (_: Throwable) {
                stagedFile?.delete()
                withContext(NonCancellable + Dispatchers.Main.immediate) {
                    try {
                        pending.result.error("copy_failed", "Failed to copy selected file", null)
                    } catch (_: Exception) {
                        // Flutter engine already detached.
                    }
                }
            }
        }
    }

    private fun queryDisplayName(uri: Uri): String? {
        return try {
            context.contentResolver.query(
                uri,
                arrayOf(OpenableColumns.DISPLAY_NAME),
                null,
                null,
                null,
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val idx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (idx >= 0) cursor.getString(idx) else null
                } else {
                    null
                }
            }
        } catch (_: Exception) {
            null
        }
    }

    private fun resolveAllowedExtension(
        uri: Uri,
        displayName: String,
        allowed: Set<String>,
    ): String? {
        val dot = displayName.lastIndexOf('.')
        if (dot > 0 && dot < displayName.length - 1) {
            val ext = displayName.substring(dot + 1).lowercase()
            if (ext in allowed) return ext
        }
        val mime = context.contentResolver.getType(uri)?.lowercase()
        val mapped = when (mime) {
            "audio/mpeg", "audio/mp3" -> "mp3"
            "audio/mp4", "audio/x-m4a", "audio/m4a" -> "m4a"
            "audio/aac", "audio/aacp" -> "aac"
            "audio/wav", "audio/x-wav", "audio/vnd.wave" -> "wav"
            else -> null
        }
        return if (mapped != null && mapped in allowed) mapped else null
    }
}
