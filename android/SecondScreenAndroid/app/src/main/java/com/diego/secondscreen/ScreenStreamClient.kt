package com.diego.secondscreen

import android.media.MediaCodec
import android.media.MediaFormat
import android.view.Surface
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.IOException
import java.net.InetSocketAddress
import java.net.Socket
import java.nio.ByteBuffer
import java.util.concurrent.Executors
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.TimeUnit

/**
 * Connects to the Mac, receives H.264 video and draws it on [outputSurface].
 *
 * Message layout (must match MessageProtocol.swift on the Mac):
 *   [1 byte: message type][4 bytes: payload length, big-endian][payload bytes]
 */
class ScreenStreamClient(
    private val serverAddress: String,
    private val serverPort: Int,
    private val outputSurface: Surface,
    private val onStatusChanged: (String) -> Unit,
    private val onVideoSizeReceived: (width: Int, height: Int) -> Unit,
    private val onDisconnected: () -> Unit,
) {
    @Volatile private var isRunning = false
    @Volatile private var socket: Socket? = null
    private var receiveThread: Thread? = null

    // Android forbids network writes on the UI thread, so touches are sent from this one thread
    // (one thread also keeps the messages in order).
    private val sendExecutor = Executors.newSingleThreadExecutor()
    @Volatile private var socketOutputStream: DataOutputStream? = null

    // Only used on the receive thread.
    private var videoDecoder: MediaCodec? = null
    private var videoWidth = 0
    private var videoHeight = 0
    private var sequenceParameterSet: ByteArray? = null
    private var pictureParameterSet: ByteArray? = null
    private var hasReceivedKeyFrame = false

    // The decoder tells us (on its own thread) which input buffers are free.
    private val availableInputBufferIndices = LinkedBlockingQueue<Int>()

    fun start() {
        isRunning = true
        receiveThread = Thread({ runReceiveLoop() }, "ScreenStreamReceiveThread").also { it.start() }
    }

    fun stop() {
        isRunning = false
        sendExecutor.shutdownNow()
        try { socket?.close() } catch (_: Exception) {}
        receiveThread?.join(1000) // Wait so the decoder is released before the surface is destroyed.
        receiveThread = null
    }

    private fun runReceiveLoop() {
        try {
            onStatusChanged("Connecting to $serverAddress:$serverPort...")
            val newSocket = Socket()
            socket = newSocket
            newSocket.tcpNoDelay = true
            newSocket.connect(InetSocketAddress(serverAddress, serverPort), CONNECTION_TIMEOUT_MILLISECONDS)
            onStatusChanged("Connected. Waiting for video...")
            socketOutputStream = DataOutputStream(BufferedOutputStream(newSocket.getOutputStream()))

            val inputStream = DataInputStream(BufferedInputStream(newSocket.getInputStream(), 1 shl 16))
            while (isRunning) {
                val messageType = inputStream.readUnsignedByte()
                val payloadLength = inputStream.readInt()
                if (payloadLength < 0 || payloadLength > MAXIMUM_PAYLOAD_BYTES) {
                    throw IllegalStateException("Invalid payload length: $payloadLength")
                }
                val payload = ByteArray(payloadLength)
                inputStream.readFully(payload)
                handleMessage(messageType, payload)
            }
        } catch (exception: Exception) {
            if (isRunning) onStatusChanged("Disconnected: ${exception.message}")
        } finally {
            sendExecutor.shutdownNow() // Also when the connection drops by itself, so the thread ends.
            releaseDecoder()
            try { socket?.close() } catch (_: Exception) {}
            val endedUnexpectedly = isRunning
            isRunning = false
            if (endedUnexpectedly) onDisconnected()
        }
    }

    /**
     * Sends one finger event to the Mac. [normalizedX] and [normalizedY] go from 0 to 1
     * relative to the video, so the phone does not need to know the Mac resolution.
     * Safe to call from the UI thread.
     */
    fun sendTouchEvent(action: Int, normalizedX: Float, normalizedY: Float) {
        val outputStream = socketOutputStream ?: return
        if (!isRunning) return
        try {
            sendExecutor.execute {
                try {
                    // DataOutputStream writes big-endian, like the Mac expects.
                    outputStream.writeByte(MESSAGE_TYPE_TOUCH_EVENT)
                    outputStream.writeInt(TOUCH_EVENT_PAYLOAD_BYTES)
                    outputStream.writeByte(action)
                    outputStream.writeFloat(normalizedX)
                    outputStream.writeFloat(normalizedY)
                    outputStream.flush() // Send now: a touch that waits in a buffer feels laggy.
                } catch (_: IOException) {
                    // The receive loop notices the broken connection and reports it.
                }
            }
        } catch (_: RejectedExecutionException) {
            // stop() was called meanwhile: nothing to send.
        }
    }

    private fun handleMessage(messageType: Int, payload: ByteArray) {
        when (messageType) {
            MESSAGE_TYPE_VIDEO_SIZE -> {
                val payloadBuffer = ByteBuffer.wrap(payload) // ByteBuffer is big-endian by default.
                videoWidth = payloadBuffer.int
                videoHeight = payloadBuffer.int
                onVideoSizeReceived(videoWidth, videoHeight)
                onStatusChanged("Receiving ${videoWidth}x$videoHeight")
                createDecoderIfReady()
            }
            MESSAGE_TYPE_SEQUENCE_PARAMETER_SET -> {
                sequenceParameterSet = payload
                createDecoderIfReady()
            }
            MESSAGE_TYPE_PICTURE_PARAMETER_SET -> {
                pictureParameterSet = payload
                createDecoderIfReady()
            }
            MESSAGE_TYPE_VIDEO_KEY_FRAME -> {
                if (videoDecoder != null) {
                    hasReceivedKeyFrame = true
                    queueFrameForDecoding(payload)
                }
            }
            MESSAGE_TYPE_VIDEO_DELTA_FRAME -> {
                // A delta frame without a previous key frame would show a broken image.
                if (hasReceivedKeyFrame) queueFrameForDecoding(payload)
            }
        }
    }

    private fun createDecoderIfReady() {
        if (videoDecoder != null) return
        val currentSequenceParameterSet = sequenceParameterSet ?: return
        val currentPictureParameterSet = pictureParameterSet ?: return
        if (videoWidth == 0 || videoHeight == 0) return

        val videoFormat = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, videoWidth, videoHeight)
        videoFormat.setByteBuffer("csd-0", ByteBuffer.wrap(ANNEX_B_START_CODE + currentSequenceParameterSet))
        videoFormat.setByteBuffer("csd-1", ByteBuffer.wrap(ANNEX_B_START_CODE + currentPictureParameterSet))
        videoFormat.setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, videoWidth * videoHeight)

        val decoder = MediaCodec.createDecoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
        decoder.setCallback(object : MediaCodec.Callback() {
            override fun onInputBufferAvailable(codec: MediaCodec, index: Int) {
                availableInputBufferIndices.offer(index)
            }

            override fun onOutputBufferAvailable(codec: MediaCodec, index: Int, info: MediaCodec.BufferInfo) {
                // render = true: show this frame on the surface right away.
                try { codec.releaseOutputBuffer(index, true) } catch (_: IllegalStateException) {}
            }

            override fun onError(codec: MediaCodec, exception: MediaCodec.CodecException) {
                onStatusChanged("Decoder error: ${exception.message}")
            }

            override fun onOutputFormatChanged(codec: MediaCodec, format: MediaFormat) {}
        })
        decoder.configure(videoFormat, outputSurface, null, 0)
        decoder.start()

        videoDecoder = decoder
        hasReceivedKeyFrame = false
    }

    private fun queueFrameForDecoding(frameData: ByteArray) {
        val decoder = videoDecoder ?: return
        val inputBufferIndex = availableInputBufferIndices.poll(INPUT_BUFFER_TIMEOUT_MILLISECONDS, TimeUnit.MILLISECONDS)
        if (inputBufferIndex == null) {
            // The decoder is too busy: drop this frame and wait for the next key frame.
            hasReceivedKeyFrame = false
            return
        }

        val inputBuffer = decoder.getInputBuffer(inputBufferIndex) ?: return
        inputBuffer.clear()
        if (frameData.size > inputBuffer.capacity()) {
            availableInputBufferIndices.offer(inputBufferIndex) // Give the buffer back.
            hasReceivedKeyFrame = false
            onStatusChanged("Frame too big for the decoder (${frameData.size} bytes)")
            return
        }
        inputBuffer.put(frameData)
        decoder.queueInputBuffer(inputBufferIndex, 0, frameData.size, System.nanoTime() / 1000, 0)
    }

    private fun releaseDecoder() {
        videoDecoder?.let { decoder ->
            try { decoder.stop() } catch (_: Exception) {}
            try { decoder.release() } catch (_: Exception) {}
        }
        videoDecoder = null
        availableInputBufferIndices.clear()
    }

    companion object {
        private const val MESSAGE_TYPE_VIDEO_SIZE = 1
        private const val MESSAGE_TYPE_SEQUENCE_PARAMETER_SET = 2
        private const val MESSAGE_TYPE_PICTURE_PARAMETER_SET = 3
        private const val MESSAGE_TYPE_VIDEO_DELTA_FRAME = 4
        private const val MESSAGE_TYPE_VIDEO_KEY_FRAME = 5

        // Phone → Mac (must match ClientMessageType in MessageProtocol.swift).
        private const val MESSAGE_TYPE_TOUCH_EVENT = 20
        private const val TOUCH_EVENT_PAYLOAD_BYTES = 9
        const val TOUCH_ACTION_DOWN = 0
        const val TOUCH_ACTION_MOVE = 1
        const val TOUCH_ACTION_UP = 2

        private const val CONNECTION_TIMEOUT_MILLISECONDS = 5000
        private const val INPUT_BUFFER_TIMEOUT_MILLISECONDS = 100L
        private const val MAXIMUM_PAYLOAD_BYTES = 20 * 1024 * 1024
        private val ANNEX_B_START_CODE = byteArrayOf(0, 0, 0, 1)
    }
}
