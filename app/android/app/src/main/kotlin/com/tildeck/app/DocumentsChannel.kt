package com.tildeck.app

import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.ClipboardManager
import android.content.ContentResolver
import android.content.Intent
import android.database.Cursor
import android.database.SQLException
import android.net.Uri
import android.os.Build
import android.provider.DocumentsContract
import android.provider.DocumentsContract.Document
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.system.ErrnoException
import android.system.OsConstants
import android.webkit.MimeTypeMap
import androidx.activity.ComponentActivity
import androidx.activity.result.ActivityResultLauncher
import androidx.activity.result.contract.ActivityResultContracts
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.io.Closeable
import java.io.FileInputStream
import java.io.FileNotFoundException
import java.io.FileOutputStream
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.atomic.AtomicInteger

class DocumentsChannel(private val activity: ComponentActivity, messenger: BinaryMessenger) {
    private val resolver = activity.contentResolver
    private val downloads = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) PhoneDownloads(resolver) else null
    private val open = ConcurrentHashMap<Int, Closeable>()
    private val lastId = AtomicInteger()
    private val received = LinkedBlockingQueue<Intent>(MOST_WAITING_SHARES)
    private var pending: MethodChannel.Result? = null
    private var keepAccess = false

    private val filePicker: ActivityResultLauncher<Array<String>> =
        activity.activityResultRegistry.register("tildeck-pick-files", ActivityResultContracts.OpenMultipleDocuments()) { uris ->
            answer { uris.mapNotNull(::describe) }
        }
    private val folderPicker: ActivityResultLauncher<Uri?> =
        activity.activityResultRegistry.register("tildeck-pick-folder", ActivityResultContracts.OpenDocumentTree()) { tree ->
            answer { tree?.let(::chosenFolder) }
        }

    private val channel = MethodChannel(
        messenger,
        "tildeck/documents",
        StandardMethodCodec.INSTANCE,
        messenger.makeBackgroundTaskQueue(BinaryMessenger.TaskQueueOptions().setIsSerial(false)),
    )

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "pickFiles" -> pick(result) { filePicker.launch(arrayOf("*/*")) }
                "pickFolder" -> pick(result) {
                    keepAccess = call.argument<Boolean>("keep") == true
                    folderPicker.launch(null)
                }
                else -> guarded(result) { handle(call) }
            }
        }
    }

    fun receive(shared: Intent) {
        received.offer(shared)
        channel.invokeMethod("shared", null)
    }

    private fun pick(result: MethodChannel.Result, launch: () -> Unit) = activity.runOnUiThread {
        pending?.success(null)
        pending = result
        try {
            launch()
        } catch (_: ActivityNotFoundException) {
            pending = null
            result.error("failed", "No document picker", null)
        }
    }

    private fun answer(value: () -> Any?) {
        val result = pending ?: return
        pending = null
        guarded(result, value)
    }

    private fun guarded(result: MethodChannel.Result, work: () -> Any?) {
        try {
            result.success(work())
        } catch (e: FileNotFoundException) {
            result.error("missing", e.toString(), null)
        } catch (e: IOException) {
            val full = (e.cause as? ErrnoException)?.errno == OsConstants.ENOSPC
            result.error(if (full) "space" else "failed", e.toString(), null)
        } catch (e: SecurityException) {
            result.error("access", e.toString(), null)
        } catch (e: RuntimeException) {
            result.error("failed", e.toString(), null)
        }
    }

    private fun handle(call: MethodCall): Any? {
        fun uri(name: String = "uri"): Uri = Uri.parse(call.argument<String>(name)!!)
        fun name() = call.argument<String>("name")!!
        fun offset() = call.argument<Number>("offset")!!.toLong()
        return when (call.method) {
            "canUse" -> canUse(uri())
            "list" -> children(uri())
            "downloads" -> downloads?.root()
            "find" -> {
                val folder = uri("folder")
                val phone = inDownloads(folder)
                if (phone == null) find(folder, name(), call.argument<String>("known")) else phone.find(folder, name())
            }
            "info" -> info(uri())
            "create" -> {
                val folder = uri("folder")
                val isFolder = call.argument<Boolean>("isFolder")!!
                inDownloads(folder)?.create(folder, name(), isFolder) ?: create(folder, name(), isFolder)
            }
            "rename" -> inDownloads(uri())?.rename(uri(), name())
                ?: (DocumentsContract.renameDocument(resolver, uri(), name()) ?: uri()).toString()
            "delete" -> {
                inDownloads(uri())?.delete(uri()) ?: DocumentsContract.deleteDocument(resolver, uri())
                null
            }
            "openRead" -> keep(openRead(uri(), offset()))
            "read" -> read(open.getValue(call.argument<Int>("id")!!) as InputStream, call.argument<Int>("max")!!)
            "openWrite" -> keep(openWrite(uri(), offset()))
            "write" -> {
                (open.getValue(call.argument<Int>("id")!!) as OutputStream).write(call.argument<ByteArray>("bytes")!!)
                null
            }
            "writeAll" -> {
                openWrite(uri(), offset()).use { it.write(call.argument<ByteArray>("bytes")!!) }
                null
            }
            "close" -> {
                open.remove(call.argument<Int>("id")!!)?.close()
                null
            }
            "view" -> show(Intent(Intent.ACTION_VIEW).setDataAndType(uri(), typeOf(uri())))
            "share" -> share(uri())
            "clipboard" -> clipboard()
            "takeShared" -> generateSequence { received.poll() }.map(::contentsOf).toList()
            else -> throw UnsupportedOperationException(call.method)
        }
    }

    private fun clipboard(): Map<String, Any?>? {
        val clip = activity.getSystemService(ClipboardManager::class.java).primaryClip ?: return null
        val files = filesIn(clip)
        val hasText = (0 until clip.itemCount).any { !clip.getItemAt(it).text.isNullOrEmpty() }
        if (files.isEmpty() || hasText) return null
        val pictures = files.all { resolver.getType(it)?.startsWith("image/") == true }
        return mapOf("files" to files.map(::given), "pictures" to pictures)
    }

    private fun contentsOf(shared: Intent): Map<String, Any?>? =
        try {
            mapOf("files" to filesIn(shared.clipData).map(::given), "text" to shared.getStringExtra(Intent.EXTRA_TEXT))
        } catch (_: RuntimeException) {
            null
        }

    private fun filesIn(clip: ClipData?): List<Uri> = (0 until (clip?.itemCount ?: 0))
        .mapNotNull { clip!!.getItemAt(it).uri }
        .filter { it.scheme == ContentResolver.SCHEME_CONTENT }

    private fun given(uri: Uri): Map<String, Any?> {
        val found = info(uri)
        val name = found?.get("name") as String? ?: uri.lastPathSegment?.substringAfterLast('/') ?: "file"
        val extension = MimeTypeMap.getSingleton().getExtensionFromMimeType(resolver.getType(uri))
        val fullName = if ('.' in name || extension == null) name else "$name.$extension"
        return (found ?: mapOf("uri" to uri.toString(), "folder" to false, "renames" to false)) + ("name" to fullName)
    }

    private fun inDownloads(uri: Uri): PhoneDownloads? = downloads?.takeIf { uri.authority == MediaStore.AUTHORITY }

    private fun info(uri: Uri): Map<String, Any?>? =
        inDownloads(uri).let { if (it == null) describe(uri) else it.describe(uri) }

    private fun typeOf(uri: Uri): String? = inDownloads(uri)?.typeOf(uri) ?: resolver.getType(uri)

    private fun keep(stream: Closeable): Int {
        val id = lastId.incrementAndGet()
        open[id] = stream
        return id
    }

    private fun canUse(document: Uri): Boolean =
        resolver.persistedUriPermissions.any {
            it.isWritePermission && document.toString().startsWith(it.uri.toString())
        } && describe(document) != null

    private fun chosenFolder(tree: Uri): Map<String, Any?>? {
        if (keepAccess) {
            resolver.takePersistableUriPermission(
                tree,
                Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION,
            )
        }
        return describe(DocumentsContract.buildDocumentUriUsingTree(tree, DocumentsContract.getTreeDocumentId(tree)))
    }

    private fun describe(document: Uri): Map<String, Any?>? =
        try {
            describe(document, COLUMNS)
        } catch (_: SQLException) {
            null
        } ?: describe(document, OPENABLE_COLUMNS)

    private fun describe(document: Uri, columns: Array<String>): Map<String, Any?>? =
        try {
            resolver.query(document, columns, null, null, null)?.use { row ->
                if (row.moveToFirst()) row(row, document) else null
            }
        } catch (_: IllegalArgumentException) {
            null
        }

    private fun children(folder: Uri): List<Map<String, Any?>> {
        val children = DocumentsContract.buildChildDocumentsUriUsingTree(folder, DocumentsContract.getDocumentId(folder))
        val found = ArrayList<Map<String, Any?>>()
        resolver.query(children, COLUMNS, null, null, null)?.use { rows ->
            while (rows.moveToNext()) {
                found.add(row(rows, DocumentsContract.buildDocumentUriUsingTree(folder, rows.getString(0))))
            }
        }
        return found
    }

    private fun find(folder: Uri, name: String, known: String?): Map<String, Any?>? {
        fun named(document: Map<String, Any?>) = document["name"] == name
        val stillThere = known?.let(Uri::parse)?.takeIf { isIn(folder, it) }?.let(::describe)?.takeIf(::named)
        return stillThere ?: children(folder).firstOrNull(::named)?.let { describe(Uri.parse(it["uri"] as String)) }
    }

    private fun isIn(folder: Uri, document: Uri): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return false
        val path = try {
            DocumentsContract.findDocumentPath(resolver, document)?.path
        } catch (_: FileNotFoundException) {
            null
        } catch (_: RuntimeException) {
            null
        }
        return path != null && path.size > 1 && path[path.size - 2] == DocumentsContract.getDocumentId(folder)
    }

    private fun row(row: Cursor, uri: Uri): Map<String, Any?> {
        fun column(name: String) = row.getColumnIndex(name).takeIf { it >= 0 && !row.isNull(it) }
        return mapOf(
            "uri" to uri.toString(),
            "name" to (column(Document.COLUMN_DISPLAY_NAME)?.let(row::getString) ?: "file"),
            "folder" to (column(Document.COLUMN_MIME_TYPE)?.let(row::getString) == Document.MIME_TYPE_DIR),
            "size" to column(Document.COLUMN_SIZE)?.let(row::getLong),
            "modified" to column(Document.COLUMN_LAST_MODIFIED)?.let(row::getLong),
            "renames" to ((column(Document.COLUMN_FLAGS)?.let(row::getInt) ?: 0) and Document.FLAG_SUPPORTS_RENAME != 0),
        )
    }

    private fun create(folder: Uri, name: String, isFolder: Boolean): String {
        val type = if (isFolder) Document.MIME_TYPE_DIR else "application/octet-stream"
        val made = DocumentsContract.createDocument(resolver, folder, type, name)
        return (made ?: throw IOException("The folder took no new document")).toString()
    }

    private fun openRead(uri: Uri, offset: Long): InputStream {
        val descriptor = resolver.openFileDescriptor(uri, "r")
        if (descriptor != null && descriptor.statSize >= 0) {
            return android.os.ParcelFileDescriptor.AutoCloseInputStream(descriptor).also { skip(it, offset) }
        }
        descriptor?.close()
        return (resolver.openInputStream(uri) ?: throw FileNotFoundException(uri.toString())).also { skip(it, offset) }
    }

    private fun skip(stream: InputStream, bytes: Long) {
        if (stream is FileInputStream && bytes > 0) {
            stream.channel.position(bytes)
            return
        }
        var left = bytes
        while (left > 0) {
            val skipped = stream.skip(left)
            if (skipped <= 0) throw IOException("The file ended early")
            left -= skipped
        }
    }

    private fun read(stream: InputStream, max: Int): ByteArray? {
        val piece = ByteArray(max)
        val count = stream.read(piece)
        return if (count < 0) null else piece.copyOf(count)
    }

    private fun openWrite(uri: Uri, offset: Long): OutputStream {
        if (offset == 0L) return resolver.openOutputStream(uri, "wt") ?: throw FileNotFoundException(uri.toString())
        val descriptor = resolver.openFileDescriptor(uri, "rw") ?: throw FileNotFoundException(uri.toString())
        return android.os.ParcelFileDescriptor.AutoCloseOutputStream(descriptor).also { stream: FileOutputStream ->
            stream.channel.truncate(offset)
            stream.channel.position(offset)
        }
    }

    private fun share(uri: Uri): Boolean {
        val send = Intent(Intent.ACTION_SEND)
            .setType(typeOf(uri) ?: "application/octet-stream")
            .putExtra(Intent.EXTRA_STREAM, uri)
        send.clipData = ClipData.newRawUri(null, uri)
        send.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        return show(Intent.createChooser(send, null))
    }

    private fun show(intent: Intent): Boolean =
        try {
            activity.startActivity(intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION))
            true
        } catch (_: ActivityNotFoundException) {
            false
        }

    private companion object {
        const val MOST_WAITING_SHARES = 20
        val COLUMNS = arrayOf(
            Document.COLUMN_DOCUMENT_ID,
            Document.COLUMN_DISPLAY_NAME,
            Document.COLUMN_MIME_TYPE,
            Document.COLUMN_SIZE,
            Document.COLUMN_LAST_MODIFIED,
            Document.COLUMN_FLAGS,
        )
        val OPENABLE_COLUMNS = arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE)
    }
}
