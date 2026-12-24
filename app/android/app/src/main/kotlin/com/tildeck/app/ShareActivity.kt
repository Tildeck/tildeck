package com.tildeck.app

import android.app.Activity
import android.content.ClipData
import android.content.ContentResolver
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.os.Parcelable

class ShareActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val forward = MainActivity.frontIntent(this)
            .putExtra(MainActivity.EXTRA_SHARED, true)
            .putExtra(Intent.EXTRA_TEXT, intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString())
        files().map(ClipData::Item).takeIf { it.isNotEmpty() }?.let { items ->
            forward.clipData = ClipData(null, arrayOf("*/*"), items.first()).apply { items.drop(1).forEach(::addItem) }
            forward.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        try {
            startActivity(forward)
        } catch (_: SecurityException) {
            startActivity(forward.apply { clipData = null })
        }
        finish()
    }

    @Suppress("DEPRECATION")
    private fun files(): List<Uri> {
        val shared = if (intent.action == Intent.ACTION_SEND_MULTIPLE) {
            intent.getParcelableArrayListExtra<Parcelable>(Intent.EXTRA_STREAM).orEmpty()
        } else {
            listOf(intent.getParcelableExtra<Parcelable>(Intent.EXTRA_STREAM))
        }
        return shared.filterIsInstance<Uri>().filter { it.scheme == ContentResolver.SCHEME_CONTENT }
    }
}
