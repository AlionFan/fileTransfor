package cn.joybeat.file_relay

import android.app.Activity
import android.content.Intent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    private var exportResult: MethodChannel.Result? = null
    private var exportFile: File? = null
    private val exportRequest = 4817

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "file_relay/export")
            .setMethodCallHandler { call, result ->
                if (call.method != "save") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                if (exportResult != null) {
                    result.error("BUSY", "Another export is in progress", null)
                    return@setMethodCallHandler
                }
                val path = call.argument<String>("path")
                val source = path?.let { File(it).canonicalFile }
                val dataRoot = File(applicationInfo.dataDir).canonicalPath + File.separator
                if (source == null || !source.isFile || !source.path.startsWith(dataRoot)) {
                    result.error("INVALID_FILE", "Invalid application download", null)
                    return@setMethodCallHandler
                }
                val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                    addCategory(Intent.CATEGORY_OPENABLE)
                    type = "application/octet-stream"
                    putExtra(Intent.EXTRA_TITLE, call.argument<String>("name") ?: source.name)
                }
                exportResult = result
                exportFile = source
                try {
                    startActivityForResult(intent, exportRequest)
                } catch (error: Exception) {
                    exportResult = null
                    exportFile = null
                    result.error("EXPORT_FAILED", error.message, null)
                }
            }
    }

    @Deprecated("Activity result bridge required by the Flutter method channel")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode != exportRequest) {
            super.onActivityResult(requestCode, resultCode, data)
            return
        }
        val result = exportResult ?: return
        val source = exportFile
        exportResult = null
        exportFile = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null || source == null) {
            result.success(false)
            return
        }
        Thread {
            try {
                contentResolver.openOutputStream(uri, "wt").use { output ->
                    requireNotNull(output) { "Cannot open destination" }
                    source.inputStream().use { input -> input.copyTo(output, 256 * 1024) }
                }
                runOnUiThread { result.success(true) }
            } catch (error: Exception) {
                runOnUiThread { result.error("EXPORT_FAILED", error.message, null) }
            }
        }.start()
    }
}
