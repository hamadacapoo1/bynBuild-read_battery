package com.bynbuild.battery_checker

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.hardware.usb.UsbConstants
import android.hardware.usb.UsbDevice
import android.hardware.usb.UsbDeviceConnection
import android.hardware.usb.UsbEndpoint
import android.hardware.usb.UsbInterface
import android.hardware.usb.UsbManager
import android.os.BatteryManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.nio.charset.StandardCharsets

class MainActivity : FlutterActivity() {
    private val CHANNEL = "com.bynbuild.battery_checker/usb"
    private val STREAM_CHANNEL = "com.bynbuild.battery_checker/usb_stream"
    private val ACTION_USB_PERMISSION = "com.bynbuild.battery_checker.USB_PERMISSION"

    private var eventSink: EventChannel.EventSink? = null
    private var usbConnection: UsbDeviceConnection? = null
    private var usbInterface: UsbInterface? = null
    private var readThread: Thread? = null
    @Volatile private var isReading = false
    private val mainHandler = Handler(Looper.getMainLooper())

    private val usbPermissionReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (ACTION_USB_PERMISSION == intent.action) {
                synchronized(this) {
                    val device: UsbDevice? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                        intent.getParcelableExtra(UsbManager.EXTRA_DEVICE, UsbDevice::class.java)
                    } else {
                        @Suppress("DEPRECATION")
                        intent.getParcelableExtra(UsbManager.EXTRA_DEVICE)
                    }
                    if (intent.getBooleanExtra(UsbManager.EXTRA_PERMISSION_GRANTED, false) && device != null) {
                        openSerialDevice(device, 9600)
                    }
                }
            }
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        val filter = IntentFilter(ACTION_USB_PERMISSION)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            registerReceiver(usbPermissionReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            registerReceiver(usbPermissionReceiver, filter)
        }

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, STREAM_CHANNEL)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    eventSink = events
                }

                override fun onCancel(arguments: Any?) {
                    eventSink = null
                }
            })

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "scanDevices" -> {
                        val usbManager = getSystemService(Context.USB_SERVICE) as UsbManager
                        val devices = usbManager.deviceList.values.toList()
                        if (devices.isEmpty()) {
                            result.success(mapOf(
                                "connected" to false,
                                "deviceName" to "لا يوجد جهاز USB متصل عبر OTG"
                            ))
                        } else {
                            val dev = devices.first()
                            val name = "${dev.productName ?: "USB Device"} (${String.format("%04X:%04X", dev.vendorId, dev.productId)})"
                            result.success(mapOf(
                                "connected" to true,
                                "deviceName" to name
                            ))
                        }
                    }
                    "connectSerial" -> {
                        val baudRate = call.argument<Int>("baudRate") ?: 9600
                        val usbManager = getSystemService(Context.USB_SERVICE) as UsbManager
                        val devices = usbManager.deviceList.values.toList()
                        if (devices.isEmpty()) {
                            result.success(mapOf(
                                "success" to false,
                                "error" to "لم يتم اكتشاف أي جهاز على منفذ OTG. تأكد من توصيل المحول."
                            ))
                            return@setMethodCallHandler
                        }
                        val device = devices.first()
                        if (!usbManager.hasPermission(device)) {
                            val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) PendingIntent.FLAG_MUTABLE else 0
                            val pi = PendingIntent.getBroadcast(this, 0, Intent(ACTION_USB_PERMISSION), flags)
                            usbManager.requestPermission(device, pi)
                            result.success(mapOf(
                                "success" to false,
                                "error" to "تم طلب إذن الوصول إلى USB، وافق على النافذة ثم اضغط بدء القراءة مرة أخرى."
                            ))
                            return@setMethodCallHandler
                        }
                        val ok = openSerialDevice(device, baudRate)
                        if (ok) {
                            result.success(mapOf(
                                "success" to true,
                                "deviceName" to (device.productName ?: "USB Serial")
                            ))
                        } else {
                            result.success(mapOf(
                                "success" to false,
                                "error" to "الجهاز المتصل لا يدعم إرسال بيانات قراءة الجهد (Bulk IN)."
                            ))
                        }
                    }
                    "disconnectSerial" -> {
                        stopReading()
                        result.success(true)
                    }
                    "getBatteryPortStatus" -> {
                        result.success(readPhoneBatteryPort())
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun openSerialDevice(device: UsbDevice, baudRate: Int): Boolean {
        stopReading()
        val usbManager = getSystemService(Context.USB_SERVICE) as UsbManager
        val connection = usbManager.openDevice(device) ?: return false

        var targetInterface: UsbInterface? = null
        var inEndpoint: UsbEndpoint? = null

        for (i in 0 until device.interfaceCount) {
            val iface = device.getInterface(i)
            for (j in 0 until iface.endpointCount) {
                val ep = iface.getEndpoint(j)
                if (ep.type == UsbConstants.USB_ENDPOINT_XFER_BULK && ep.direction == UsbConstants.USB_DIR_IN) {
                    targetInterface = iface
                    inEndpoint = ep
                    break
                }
            }
            if (inEndpoint != null) break
        }

        if (targetInterface == null || inEndpoint == null) {
            connection.close()
            return false
        }

        if (!connection.claimInterface(targetInterface, true)) {
            connection.close()
            return false
        }

        val lineCoding = byteArrayOf(
            (baudRate and 0xff).toByte(),
            ((baudRate shr 8) and 0xff).toByte(),
            ((baudRate shr 16) and 0xff).toByte(),
            ((baudRate shr 24) and 0xff).toByte(),
            0x00, 0x00, 0x08
        )
        connection.controlTransfer(0x21, 0x20, 0, 0, lineCoding, lineCoding.size, 500)
        connection.controlTransfer(0x21, 0x22, 0x03, 0, null, 0, 500)

        usbConnection = connection
        usbInterface = targetInterface
        isReading = true

        val endpoint = inEndpoint
        readThread = Thread {
            val buffer = ByteArray(128)
            val sb = StringBuilder()
            while (isReading) {
                val len = connection.bulkTransfer(endpoint, buffer, buffer.size, 500)
                if (len > 0) {
                    val chunk = String(buffer, 0, len, StandardCharsets.UTF_8)
                    sb.append(chunk)
                    var newlineIdx = sb.indexOf("\n")
                    while (newlineIdx != -1) {
                        val line = sb.substring(0, newlineIdx).trim()
                        sb.delete(0, newlineIdx + 1)
                        if (line.isNotEmpty()) {
                            mainHandler.post { eventSink?.success(line) }
                        }
                        newlineIdx = sb.indexOf("\n")
                    }
                }
            }
        }
        readThread?.start()
        return true
    }

    private fun stopReading() {
        isReading = false
        try {
            readThread?.join(300)
        } catch (_: Exception) {}
        readThread = null
        try {
            usbInterface?.let { usbConnection?.releaseInterface(it) }
            usbConnection?.close()
        } catch (_: Exception) {}
        usbInterface = null
        usbConnection = null
    }

    private fun readPhoneBatteryPort(): Map<String, Any> {
        val intent = registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
        val status = intent?.getIntExtra(BatteryManager.EXTRA_STATUS, -1) ?: -1
        val isCharging = status == BatteryManager.BATTERY_STATUS_CHARGING ||
                status == BatteryManager.BATTERY_STATUS_FULL
        val plugged = intent?.getIntExtra(BatteryManager.EXTRA_PLUGGED, 0) ?: 0
        val voltageMv = intent?.getIntExtra(BatteryManager.EXTRA_VOLTAGE, 0) ?: 0

        val bm = getSystemService(Context.BATTERY_SERVICE) as BatteryManager
        val currentUa = bm.getIntProperty(BatteryManager.BATTERY_PROPERTY_CURRENT_NOW)
        val currentMa = currentUa / 1000

        val source = when (plugged) {
            BatteryManager.BATTERY_PLUGGED_AC -> "شاحن حائط (AC)"
            BatteryManager.BATTERY_PLUGGED_USB -> "منفذ USB / Type-C"
            BatteryManager.BATTERY_PLUGGED_WIRELESS -> "شحن لاسلكي"
            else -> "غير متصل بمصدر شحن"
        }

        return mapOf(
            "isCharging" to isCharging,
            "voltageMv" to voltageMv,
            "currentMa" to currentMa,
            "source" to source
        )
    }

    override fun onDestroy() {
        stopReading()
        try {
            unregisterReceiver(usbPermissionReceiver)
        } catch (_: Exception) {}
        super.onDestroy()
    }
}
