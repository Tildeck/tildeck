package com.tildeck.app

import android.app.Activity
import android.os.Bundle

class LinkActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        startActivity(MainActivity.frontIntent(this).putExtra(MainActivity.EXTRA_LINK, intent.dataString))
        finish()
    }
}
