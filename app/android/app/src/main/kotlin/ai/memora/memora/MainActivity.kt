package ai.memora.memora

import android.Manifest
import android.content.Intent
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "memora/recording").setMethodCallHandler { call, result ->
            val intent = Intent(this, RecordingService::class.java)
            when (call.method) {
                "start" -> try {
                    if (Build.VERSION.SDK_INT >= 33) requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 7)
                    startForegroundService(intent.putExtra("text", call.arguments as? String))
                    result.success(null)
                } catch (e: RuntimeException) {
                    result.error("service", e.javaClass.simpleName, null)
                }
                "stop" -> { stopService(intent); result.success(null) }
                else -> result.notImplemented()
            }
        }
    }
}
