package com.tildeck.app

import android.content.ContentResolver
import android.content.ContentUris
import android.content.ContentValues
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import android.provider.MediaStore.MediaColumns
import android.webkit.MimeTypeMap
import androidx.annotation.RequiresApi
import java.io.File
import java.io.FileNotFoundException
import java.io.IOException

@RequiresApi(Build.VERSION_CODES.Q)
class PhoneDownloads(private val resolver: ContentResolver) {
    private val collection = MediaStore.Downloads.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)

    fun root(): String = place(Environment.DIRECTORY_DOWNLOADS)

    fun find(folder: Uri, name: String): Map<String, Any?>? =
        ownItem(folder, name)?.let(::describe) ?: describe(Uri.parse(place("${pathOf(folder)}/$name")))

    fun describe(uri: Uri): Map<String, Any?>? {
        if (uri.getQueryParameter(PATH) == null) return describeItem(uri)
        val file = fileAt(pathOf(uri))
        if (!file.exists()) return null
        return mapOf(
            "uri" to uri.toString(),
            "name" to file.name,
            "folder" to file.isDirectory,
            "foreign" to !file.isDirectory,
            "size" to if (file.isDirectory) null else file.length(),
            "modified" to file.lastModified(),
        )
    }

    fun create(folder: Uri, name: String, isFolder: Boolean): String {
        val path = pathOf(folder)
        if (isFolder) {
            makeFolder("$path/$name")
            return place("$path/$name")
        }
        val values = ContentValues().apply {
            put(MediaColumns.DISPLAY_NAME, name)
            put(MediaColumns.RELATIVE_PATH, "$path/")
            put(MediaColumns.MIME_TYPE, ANY_TYPE)
            put(MediaColumns.IS_PENDING, 1)
        }
        return (resolver.insert(collection, values) ?: throw IOException("Downloads took no new file")).toString()
    }

    private fun makeFolder(path: String) {
        val folder = fileAt(path)
        if (!folder.mkdirs() && !folder.exists()) makeFolderThroughAnItem(path)
        if (!folder.isDirectory) throw IOException("Downloads took no new folder")
    }

    private fun makeFolderThroughAnItem(path: String) {
        val values = ContentValues().apply {
            put(MediaColumns.DISPLAY_NAME, "tildeck.part")
            put(MediaColumns.RELATIVE_PATH, "$path/")
            put(MediaColumns.MIME_TYPE, ANY_TYPE)
            put(MediaColumns.IS_PENDING, 1)
        }
        resolver.insert(collection, values)?.let { resolver.delete(it, null, null) }
    }

    fun rename(item: Uri, name: String): String {
        val values = ContentValues().apply {
            put(MediaColumns.DISPLAY_NAME, name)
            put(MediaColumns.MIME_TYPE, ANY_TYPE)
            put(MediaColumns.IS_PENDING, 0)
        }
        if (resolver.update(own(item), values, null, null) == 0) throw FileNotFoundException(item.toString())
        return item.toString()
    }

    fun delete(item: Uri) {
        if (resolver.delete(own(item), null, null) == 0) throw FileNotFoundException(item.toString())
    }

    fun typeOf(item: Uri): String? {
        val extension = describe(item)?.get("name").toString().substringAfterLast('.', "").lowercase()
        return MimeTypeMap.getSingleton().getMimeTypeFromExtension(extension) ?: resolver.getType(item)
    }

    private fun own(uri: Uri): Uri =
        uri.takeIf { it.getQueryParameter(PATH) == null } ?: throw SecurityException("Not made by Tildeck: $uri")

    private fun ownItem(folder: Uri, name: String): Uri? = resolver.query(
        collection,
        arrayOf(MediaColumns._ID),
        "${MediaColumns.RELATIVE_PATH} = ? AND ${MediaColumns.DISPLAY_NAME} = ?",
        arrayOf("${pathOf(folder)}/", name),
        null,
    )?.use { row -> if (row.moveToFirst()) ContentUris.withAppendedId(collection, row.getLong(0)) else null }

    private fun describeItem(item: Uri): Map<String, Any?>? {
        val columns = arrayOf(MediaColumns.DISPLAY_NAME, MediaColumns.DATE_MODIFIED)
        return resolver.query(item, columns, null, null, null)?.use { row ->
            val size = sizeOf(item)
            if (size == null || !row.moveToFirst()) return null
            mapOf(
                "uri" to item.toString(),
                "name" to row.getString(0),
                "folder" to false,
                "size" to size,
                "modified" to row.getLong(1) * 1000,
                "renames" to true,
            )
        }
    }

    private fun sizeOf(item: Uri): Long? = try {
        resolver.openFileDescriptor(item, "r")?.use { it.statSize }
    } catch (_: FileNotFoundException) {
        null
    }

    private fun place(path: String): String = collection.buildUpon().appendQueryParameter(PATH, path).build().toString()

    private fun pathOf(place: Uri): String = place.getQueryParameter(PATH)!!

    @Suppress("DEPRECATION")
    private fun fileAt(path: String) = File(Environment.getExternalStorageDirectory(), path)

    private companion object {
        const val PATH = "path"
        const val ANY_TYPE = "application/octet-stream"
    }
}
