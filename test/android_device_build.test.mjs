import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { copyFileSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import test from 'node:test'

// Exercise the real shell entry point without accessing an SDK, a key or a device.
test('Android device installer only updates the selected Vault with the pinned signer', t => {
    const root = mkdtempSync(join(tmpdir(), 'vault build 测试-'))
    t.after(() => rmSync(root, { recursive: true, force: true }))
    mkdirSync(join(root, 'scripts'))
    for (const name of ['release_build.sh', 'scripts/build_android.sh']) {
        copyFileSync(new URL('../' + name, import.meta.url), join(root, name))
    }
    function tool(path, body) {
        const file = join(root, path)
        mkdirSync(dirname(file), { recursive: true })
        writeFileSync(file, '#!/bin/bash\nset -eu\n' + body + '\n', { mode: 0o755 })
    }
    const pkg = 'com.anxcye.anxReader.vaultNative'
    const signer = 'a'.repeat(64)
    const pin = join(root, 'pin')
    writeFileSync(pin, signer + '\n')
    tool('bin/flutter', 'if [[ $1 == build ]]; then test "$ORG_GRADLE_PROJECT_vaultDeviceCert" = "$EXPECTED"; fi')
    tool('bin/dart', 'exit 0')
    tool('sdk/build-tools/36.0.0/aapt', `echo "package: name='$APK_ID' versionCode='1'"`)
    tool('sdk/build-tools/36.0.0/apksigner', 'echo "Signer #1 certificate SHA-256 digest: $SIGNER"')
    tool('sdk/platform-tools/adb', `
if [[ $1 == devices ]]; then
    printf 'List of devices attached\\n%b\\n' "$DEVICES"
    exit 0
fi
[[ $1 == -s ]]
case "$3" in
    get-state) echo device ;;
    shell)
        if [[ $4 == getprop ]]; then echo arm64-v8a; else echo "package:/test/base.apk"; fi ;;
    *) echo "$*" >> operations ;;
esac
`)
    function run(opts = {}, mode = ['-d']) {
        writeFileSync(join(root, 'operations'), '')
        const result = spawnSync('/bin/bash', ['release_build.sh', 'android', ...mode], {
            cwd: root,
            env: {
                PATH: join(root, 'bin') + ':/bin:/usr/bin', HOME: root,
                ANDROID_HOME: join(root, 'sdk'), ANX_ANDROID_CERT_FILE: pin,
                EXPECTED: signer, SIGNER: signer, APK_ID: pkg,
                DEVICES: 'one device', ...opts,
            },
            encoding: 'utf8',
        })
        return [result.status, readFileSync(join(root, 'operations'), 'utf8')]
    }
    const update = ' install -r build/app/outputs/flutter-apk/app-release.apk\n'
    assert.deepEqual(run(), [0, '-s one' + update])
    assert.deepEqual(run({}, []), [0, ''])
    const multiple = { DEVICES: 'one device\\ntwo device' }
    assert.deepEqual(run({ ...multiple, ANDROID_SERIAL: 'two' }), [0, '-s two' + update])
    for (const opts of [multiple, { DEVICES: '' }, { APK_ID: 'unrelated.app' },
        { SIGNER: 'b'.repeat(64) }, { ANX_ANDROID_CERT_FILE: join(root, 'absent') }]) {
        assert.deepEqual(run(opts), [1, ''])
    }
})
