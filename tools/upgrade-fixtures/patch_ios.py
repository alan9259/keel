#!/usr/bin/env python3
"""Adds the fixture hook to an old build's DebugHarness, on a scratch checkout only (never
committed). KEEL_FIXTURE_RESTORE=<file>: restore that backup, mark her onboarded, then write
<file>.restored. KEEL_FIXTURE_EXPORT=<file>: five seconds after launch (once the build's own
launch work has run), export what this build holds to <file>."""
import sys

path = sys.argv[1] + '/Keel/App/DebugHarness.swift'
src = open(path).read()
anchor = '''        if args.contains("-uitBackupRoundtrip") {
            runBackupRoundtrip(env: env)
        }
'''
if src.count(anchor) != 1:
    sys.exit('patch_ios.py: the -uitBackupRoundtrip block moved; update the anchor')
hook = '''
        // Upgrade fixtures (tools/upgrade-fixtures): a scratch patch, never committed.
        let fixtureEnv = ProcessInfo.processInfo.environment
        if let path = fixtureEnv["KEEL_FIXTURE_RESTORE"] {
            do {
                try BackupService.restore(data: try Data(contentsOf: URL(fileURLWithPath: path)), into: env.context)
                env.markOnboarded()
                try env.context.save()
                try Data("ok".utf8).write(to: URL(fileURLWithPath: path + ".restored"))
            } catch { print("KEEL_FIXTURE error=\\(error)"); fflush(stdout) }
        }
        if let path = fixtureEnv["KEEL_FIXTURE_EXPORT"] {
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                do {
                    try BackupService.exportData(context: env.context).write(to: URL(fileURLWithPath: path))
                } catch { print("KEEL_FIXTURE error=\\(error)"); fflush(stdout) }
            }
        }
'''
open(path, 'w').write(src.replace(anchor, anchor + hook))
