package ai.mira.app

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

// - Back on the Home tab sends the app to the background (ShellScreen calls "moveToBack"), as messaging apps do, so
//   the chat stream and the call WebView stay up.
// - If the activity is closed for good anyway (system back on the sign-in screen, swiped away), the process ends
//   with it, so the next launch starts clean. (Both rules were introduced for the former chat SDK's native engine,
//   which could not serve a second Flutter engine in the same process; they are kept as they are.)
class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "ai.mira/app").setMethodCallHandler { call, result ->
            if (call.method == "moveToBack") {
                moveTaskToBack(true)
                result.success(null)
            } else {
                result.notImplemented()
            }
        }
    }

    override fun popSystemNavigator(): Boolean {
        moveTaskToBack(true)
        return true
    }

    override fun onDestroy() {
        val closing = isFinishing && !isChangingConfigurations
        super.onDestroy()
        if (closing) android.os.Process.killProcess(android.os.Process.myPid())
    }
}
