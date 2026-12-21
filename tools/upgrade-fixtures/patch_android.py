#!/usr/bin/env python3
"""Adds the fixture hook to an old build's debug harness, on a scratch checkout only (never
committed). --es uitFixtureRestore <name>: restore files/<name> the way the Backup screen does
(which also marks her onboarded), then write files/<name>.restored. --es uitFixtureExport <name>:
five seconds after launch (once the build's own launch work has run), export to files/<name>."""
import sys

path = sys.argv[1] + '/android/app/src/debug/kotlin/com/therecalibrationyears/keel/DebugHarness.kt'
src = open(path).read()

def once(anchor, new):
    global src
    if src.count(anchor) != 1:
        sys.exit('patch_android.py: anchor moved: ' + anchor.strip()[:60])
    src = src.replace(anchor, new)

once('    fun apply(intent: Intent) {\n',
     '    private var fixtureRestore: String? = null\n'
     '    private var fixtureExport: String? = null\n\n'
     '    fun apply(intent: Intent) {\n'
     '        fixtureRestore = intent.getStringExtra("uitFixtureRestore")\n'
     '        fixtureExport = intent.getStringExtra("uitFixtureExport")\n')
once('        seeds = emptyList() // once per launch, not again on recreation\n',
     '''        // Upgrade fixtures (tools/upgrade-fixtures): a scratch patch, never committed.
        fixtureRestore?.let { name ->
            val file = java.io.File(container.appContext.filesDir, name)
            val actions = container.controller.backupActions
            actions.read(file.readBytes())
            actions.restorePending()
            java.io.File(file.path + ".restored").writeText("ok")
        }
        fixtureExport?.let { name ->
            kotlinx.coroutines.delay(5_000)
            java.io.File(container.appContext.filesDir, name).writeBytes(container.controller.backupActions.exportData())
        }
        fixtureRestore = null
        fixtureExport = null
        seeds = emptyList() // once per launch, not again on recreation
''')
open(path, 'w').write(src)
