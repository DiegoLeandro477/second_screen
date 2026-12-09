package com.diego.secondscreen

import android.graphics.Color
import android.os.Bundle
import android.text.InputType
import android.view.Gravity
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.View
import android.view.ViewGroup.LayoutParams.MATCH_PARENT
import android.view.ViewGroup.LayoutParams.WRAP_CONTENT
import android.view.WindowManager
import android.widget.Button
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import androidx.appcompat.app.AppCompatActivity
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat

/**
 * One screen with:
 *  - a full-screen SurfaceView where the Mac video is drawn
 *  - a small panel to type the Mac IP address and connect
 * Tap the video to show or hide the panel.
 */
class MainActivity : AppCompatActivity(), SurfaceHolder.Callback {

    private lateinit var rootLayout: FrameLayout
    private lateinit var videoSurfaceView: SurfaceView
    private lateinit var connectionPanel: LinearLayout
    private lateinit var serverAddressInput: EditText
    private lateinit var statusTextView: TextView

    private var screenStreamClient: ScreenStreamClient? = null
    private var isSurfaceReady = false

    private val settingsPreferences by lazy { getSharedPreferences(PREFERENCES_NAME, MODE_PRIVATE) }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        buildLayout()
        hideSystemBars()
    }

    override fun onDestroy() {
        screenStreamClient?.stop()
        screenStreamClient = null
        super.onDestroy()
    }

    private fun buildLayout() {
        rootLayout = FrameLayout(this).apply { setBackgroundColor(Color.BLACK) }

        videoSurfaceView = SurfaceView(this).apply {
            holder.addCallback(this@MainActivity)
            setOnClickListener { toggleConnectionPanel() }
        }
        rootLayout.addView(videoSurfaceView, FrameLayout.LayoutParams(MATCH_PARENT, MATCH_PARENT, Gravity.CENTER))

        serverAddressInput = EditText(this).apply {
            hint = "Mac IP address (example: 192.168.0.10)"
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_URI
            setText(settingsPreferences.getString(PREFERENCE_KEY_SERVER_ADDRESS, ""))
        }
        val connectButton = Button(this).apply {
            text = "Connect"
            setOnClickListener { connectToServer() }
        }
        statusTextView = TextView(this).apply { text = "Not connected" }

        connectionPanel = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(48, 48, 48, 48)
            setBackgroundColor(Color.WHITE)
            addView(serverAddressInput, LinearLayout.LayoutParams(800, WRAP_CONTENT))
            addView(connectButton, LinearLayout.LayoutParams(MATCH_PARENT, WRAP_CONTENT))
            addView(statusTextView, LinearLayout.LayoutParams(MATCH_PARENT, WRAP_CONTENT))
        }
        rootLayout.addView(connectionPanel, FrameLayout.LayoutParams(WRAP_CONTENT, WRAP_CONTENT, Gravity.CENTER))

        setContentView(rootLayout)
    }

    private fun hideSystemBars() {
        WindowCompat.getInsetsController(window, window.decorView).apply {
            hide(WindowInsetsCompat.Type.systemBars())
            systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
        }
    }

    private fun connectToServer() {
        if (!isSurfaceReady) {
            statusTextView.text = "Video surface is not ready yet"
            return
        }
        val serverAddress = serverAddressInput.text.toString().trim()
        if (serverAddress.isEmpty()) {
            statusTextView.text = "Type the Mac IP address first"
            return
        }
        settingsPreferences.edit().putString(PREFERENCE_KEY_SERVER_ADDRESS, serverAddress).apply()

        screenStreamClient?.stop()
        screenStreamClient = ScreenStreamClient(
            serverAddress = serverAddress,
            serverPort = SERVER_PORT,
            outputSurface = videoSurfaceView.holder.surface,
            onStatusChanged = { status -> runOnUiThread { statusTextView.text = status } },
            onVideoSizeReceived = { videoWidth, videoHeight ->
                runOnUiThread {
                    fitSurfaceToVideoAspectRatio(videoWidth, videoHeight)
                    connectionPanel.visibility = View.GONE
                }
            },
            onDisconnected = { runOnUiThread { connectionPanel.visibility = View.VISIBLE } },
        ).also { it.start() }
    }

    /** Keeps the Mac image proportions (no stretching), with black bars if needed. */
    private fun fitSurfaceToVideoAspectRatio(videoWidth: Int, videoHeight: Int) {
        val containerWidth = rootLayout.width
        val containerHeight = rootLayout.height
        if (containerWidth == 0 || containerHeight == 0 || videoHeight == 0) return

        val videoAspectRatio = videoWidth.toFloat() / videoHeight
        val containerAspectRatio = containerWidth.toFloat() / containerHeight
        val (surfaceWidth, surfaceHeight) = if (videoAspectRatio > containerAspectRatio) {
            containerWidth to (containerWidth / videoAspectRatio).toInt()
        } else {
            (containerHeight * videoAspectRatio).toInt() to containerHeight
        }
        videoSurfaceView.layoutParams = FrameLayout.LayoutParams(surfaceWidth, surfaceHeight, Gravity.CENTER)
    }

    private fun toggleConnectionPanel() {
        connectionPanel.visibility =
            if (connectionPanel.visibility == View.VISIBLE) View.GONE else View.VISIBLE
    }

    // SurfaceHolder.Callback

    override fun surfaceCreated(holder: SurfaceHolder) {
        isSurfaceReady = true
    }

    override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {}

    override fun surfaceDestroyed(holder: SurfaceHolder) {
        isSurfaceReady = false
        screenStreamClient?.stop() // The decoder cannot draw on a destroyed surface.
        screenStreamClient = null
        connectionPanel.visibility = View.VISIBLE
    }

    companion object {
        private const val SERVER_PORT = 50505
        private const val PREFERENCES_NAME = "second_screen_settings"
        private const val PREFERENCE_KEY_SERVER_ADDRESS = "server_address"
    }
}
