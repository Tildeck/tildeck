package com.tildeck.app

import android.app.Activity
import android.os.Bundle

class ShortcutActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        HostShortcuts.opened = intent.getStringExtra(HostShortcuts.EXTRA_HOST)
        startActivity(MainActivity.frontIntent(this))
        finish()
    }
}
