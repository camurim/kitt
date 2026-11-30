package net.carlosamorim.kitturbo.obd

import android.annotation.SuppressLint
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothSocket
import android.content.Context
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.util.UUID
import java.util.concurrent.Executors

/**
 * Bridge Bluetooth Classic (RFCOMM / SPP) nativo para adaptadores OBD-II ELM327.
 *
 * Permite listar dispositivos pareados no Android, conectar ao perfil serial SPP
 * padrão (UUID 00001101-0000-1000-8000-00805F9B34FB) e trocar comandos AT/PID
 * até o prompt '>' do ELM327 de forma thread-safe.
 */
object KittObdBluetoothBridge {
    private const val CHANNEL_NAME = "net.carlosamorim.kitturbo/obd_bluetooth"
    private val SPP_UUID: UUID = UUID.fromString("00001101-0000-1000-8000-00805F9B34FB")

    private val mainHandler = Handler(Looper.getMainLooper())
    private val ioExecutor = Executors.newSingleThreadExecutor()

    private var appContext: Context? = null
    private var socket: BluetoothSocket? = null
    private var inputStream: InputStream? = null
    private var outputStream: OutputStream? = null
    private var connectedAddress: String? = null

    fun attach(context: Context, messenger: BinaryMessenger) {
        appContext = context.applicationContext
        MethodChannel(messenger, CHANNEL_NAME).setMethodCallHandler { call, result ->
            when (call.method) {
                "getBondedDevices" -> {
                    ioExecutor.execute {
                        try {
                            val list = listBondedDevices()
                            mainHandler.post { result.success(list) }
                        } catch (e: SecurityException) {
                            mainHandler.post {
                                result.error("PERMISSION_DENIED", e.message, null)
                            }
                        } catch (e: Exception) {
                            mainHandler.post {
                                result.error("BT_ERROR", e.message, null)
                            }
                        }
                    }
                }

                "connect" -> {
                    val address = call.argument<String>("address")?.trim().orEmpty()
                    if (address.isEmpty()) {
                        result.error("INVALID_ADDRESS", "Endereço MAC vazio.", null)
                        return@setMethodCallHandler
                    }
                    ioExecutor.execute {
                        try {
                            val ok = connectSpp(address)
                            mainHandler.post { result.success(ok) }
                        } catch (e: SecurityException) {
                            mainHandler.post {
                                result.error("PERMISSION_DENIED", e.message, null)
                            }
                        } catch (e: Exception) {
                            closeSocket()
                            mainHandler.post {
                                result.error("CONNECT_FAILED", e.message, null)
                            }
                        }
                    }
                }

                "sendCommand" -> {
                    val command = call.argument<String>("command")?.trim().orEmpty()
                    val timeoutMs = call.argument<Int>("timeoutMs") ?: 2000
                    ioExecutor.execute {
                        try {
                            val response = exchangeCommand(command, timeoutMs.toLong())
                            mainHandler.post { result.success(response) }
                        } catch (e: Exception) {
                            mainHandler.post {
                                result.error("IO_ERROR", e.message, null)
                            }
                        }
                    }
                }

                "disconnect" -> {
                    ioExecutor.execute {
                        closeSocket()
                        mainHandler.post { result.success(true) }
                    }
                }

                "isConnected" -> {
                    val alive = socket?.isConnected == true
                    result.success(alive)
                }

                else -> result.notImplemented()
            }
        }
    }

    private fun getAdapter(): BluetoothAdapter? {
        val ctx = appContext ?: return null
        val manager = ctx.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager
        return manager?.adapter
    }

    @SuppressLint("MissingPermission")
    private fun listBondedDevices(): List<Map<String, Any?>> {
        val adapter = getAdapter() ?: return emptyList()
        val bonded = adapter.bondedDevices ?: return emptyList()
        return bonded.map { device ->
            val typeStr = when (device.type) {
                BluetoothDevice.DEVICE_TYPE_LE -> "ble"
                BluetoothDevice.DEVICE_TYPE_DUAL -> "dual"
                else -> "classic"
            }
            mapOf(
                "name" to (device.name?.takeIf { it.isNotBlank() } ?: "Dispositivo Bluetooth"),
                "address" to device.address,
                "type" to typeStr,
            )
        }.sortedBy { (it["name"] as? String ?: "").lowercase() }
    }

    @SuppressLint("MissingPermission")
    private fun connectSpp(address: String): Boolean {
        if (socket?.isConnected == true && connectedAddress.equals(address, ignoreCase = true)) {
            return true
        }
        closeSocket()

        val adapter = getAdapter() ?: throw IOException("Adaptador Bluetooth indisponível.")
        if (!adapter.isEnabled) {
            throw IOException("Bluetooth desativado no dispositivo.")
        }
        val device = adapter.getRemoteDevice(address)
        try {
            adapter.cancelDiscovery()
        } catch (_: Exception) {
        }

        val btSocket = try {
            val s = device.createRfcommSocketToServiceRecord(SPP_UUID)
            s.connect()
            s
        } catch (_: Exception) {
            val fallback = device.createInsecureRfcommSocketToServiceRecord(SPP_UUID)
            fallback.connect()
            fallback
        }

        socket = btSocket
        inputStream = btSocket.inputStream
        outputStream = btSocket.outputStream
        connectedAddress = address
        return true
    }

    private fun exchangeCommand(command: String, timeoutMs: Long): String {
        val out = outputStream ?: throw IOException("OBD-II não conectado.")
        val inp = inputStream ?: throw IOException("OBD-II não conectado.")

        // Limpa bytes residuais antes de enviar novo comando
        while (inp.available() > 0) {
            inp.read()
        }

        val payload = "${command.trim()}\r".toByteArray(Charsets.US_ASCII)
        out.write(payload)
        out.flush()

        val sb = StringBuilder()
        val deadline = System.currentTimeMillis() + timeoutMs.coerceAtLeast(300L)
        val buf = ByteArray(256)

        while (System.currentTimeMillis() < deadline) {
            val available = inp.available()
            if (available > 0) {
                val read = inp.read(buf, 0, minOf(available, buf.size))
                if (read > 0) {
                    val chunk = String(buf, 0, read, Charsets.US_ASCII)
                    sb.append(chunk)
                    if (sb.indexOf(">") >= 0) {
                        break
                    }
                }
            } else {
                Thread.sleep(25)
            }
        }

        return sb.toString().replace(">", "").trim()
    }

    private fun closeSocket() {
        try {
            inputStream?.close()
        } catch (_: Exception) {
        }
        try {
            outputStream?.close()
        } catch (_: Exception) {
        }
        try {
            socket?.close()
        } catch (_: Exception) {
        }
        inputStream = null
        outputStream = null
        socket = null
        connectedAddress = null
    }
}
