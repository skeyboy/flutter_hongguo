"""Run native TV integration with actual Android D-pad/Back input via ADB.

The launcher activity lives in the `tv`/`mobile` flavor manifests, and
`flutter test -d` resolves the package/activity pair from the base
`src/main/AndroidManifest.xml` only -- it aborts with "No application found for
TargetPlatform.android_arm" before gradle even runs (see
`packages/app/integration_test/driver.dart`). So this runner builds the flavor
APK itself, installs it without letting anything uninstall the previous build,
and drives it with `flutter drive --use-application-binary`, which launches the
APK like `flutter run` instead of re-resolving it from the manifest.
"""
import argparse
import json
import os
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[1]
ADB = Path(os.environ.get('ANDROID_HOME', str(Path.home() / 'Library/Android/sdk'))) / 'platform-tools/adb'
FLUTTER = ROOT / '.fvm/flutter_sdk/bin/flutter'

# `--target-platform` names differ from the device's own ABI string.
TARGET_PLATFORMS = {
    'armeabi-v7a': 'android-arm',
    'arm64-v8a': 'android-arm64',
    'x86_64': 'android-x64',
    'x86': 'android-x86',
}


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument('--device', required=True)
    parser.add_argument('--allow-no-keys', action='store_true', help='Allow tests that do not exercise remote input')
    parser.add_argument('--test', default='integration_test/tv_remote_test.dart')
    parser.add_argument('--flavor', default='tv', help='Gradle flavor whose manifest owns the launcher activity')
    parser.add_argument('--package', help='Application id (default: the tv flavor suffix convention)')
    parser.add_argument('--input-source', choices=['adb', 'emulator'], default='adb')
    parser.add_argument('--output', type=Path, default=ROOT / 'build/verification/tv-emulator')
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    if args.package is None:
        # `applicationIdSuffix = ".tv"` in packages/app/android/app/build.gradle.kts.
        args.package = 'com.example.hongguo_app' + ('.tv' if args.flavor == 'tv' else '')

    def adb(*command, check=True):
        result = subprocess.run([str(ADB), '-s', args.device, *command], text=True,
                                capture_output=True, timeout=120)
        if check and result.returncode:
            raise SystemExit('adb %s failed: %s' % (' '.join(command), result.stderr.strip() or result.stdout.strip()))
        return result.stdout.strip()

    profile = {
        'device': args.device,
        'abi': adb('shell', 'getprop', 'ro.product.cpu.abi'),
        'android': adb('shell', 'getprop', 'ro.build.version.release'),
        'features': adb('shell', 'pm', 'list', 'features').splitlines(),
        'display': adb('shell', 'wm', 'size'),
        'density': adb('shell', 'wm', 'density'),
        'input_source': args.input_source,
        'flavor': args.flavor,
    }
    platform = TARGET_PLATFORMS.get(profile['abi'])
    if platform is None:
        raise SystemExit('Unsupported device ABI: %s' % profile['abi'])
    profile['target_platform'] = platform
    (args.output / 'device.json').write_text(json.dumps(profile, ensure_ascii=False, indent=2) + '\n')

    env = os.environ.copy()
    env['HONGGUO_TEST_ABI'] = profile['abi']
    app = ROOT / 'packages/app'
    apk = app / ('build/app/outputs/flutter-apk/app-%s-debug.apk' % args.flavor)

    print('BUILD=%s flavor=%s target=%s' % (platform, args.flavor, args.test), flush=True)
    build = subprocess.run(
        [str(FLUTTER), 'build', 'apk', '--debug', '--flavor', args.flavor, '--target', args.test,
         '--target-platform', platform, '--dart-define=HONGGUO_SYSTEM_DPAD=true'],
        cwd=app, env=env, text=True, capture_output=True)
    (args.output / 'build.log').write_text(build.stdout + build.stderr)
    if build.returncode or not apk.is_file():
        raise SystemExit('Gradle build failed; see %s' % (args.output / 'build.log'))

    # `-r` replaces in place and `-d` accepts a version code that is lower than a
    # previously installed split-per-abi build (1000 * abi + build). Neither
    # uninstalls: app data and the signed-in state survive the run. Flutter's own
    # install path uninstalls on INSTALL_FAILED_VERSION_DOWNGRADE, which is why the
    # APK is pushed here instead.
    install = subprocess.run([str(ADB), '-s', args.device, 'install', '--no-streaming', '-r', '-d', str(apk)],
                             text=True, capture_output=True, timeout=600)
    (args.output / 'install.log').write_text(install.stdout + install.stderr)
    if install.returncode:
        raise SystemExit('Install failed, previous build left untouched: %s'
                         % (install.stderr.strip() or install.stdout.strip()))
    print('INSTALL=ok %s' % apk.name, flush=True)

    # A copy already running (the user may have opened the app) keeps the old VM
    # service around, and the driver then attaches to a process that is not the
    # test entrypoint: the run dies with "Service has disappeared". Stop it first
    # so the drive launch below is the only instance.
    adb('shell', 'am', 'force-stop', args.package)

    command = [str(FLUTTER), 'drive',
               '--driver=integration_test/driver.dart', '--target=' + args.test,
               '--use-application-binary=' + str(apk), '--no-pub',
               '--dart-define=HONGGUO_SYSTEM_DPAD=true', '-d', args.device]
    remote = None
    if args.input_source == 'emulator':
        from emulator_remote import EmulatorRemote
        remote = EmulatorRemote(args.device)
    keys = []
    result = 1
    with (args.output / 'system-dpad-test.log').open('w') as log:
        process = subprocess.Popen(command, cwd=app, env=env,
                                   stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                   text=True, bufsize=1)
        try:
            for line in process.stdout:
                print(line, end='', flush=True)
                log.write(line)
                log.flush()
                capture = re.search(r'TV_SCREENSHOT=([a-z0-9-]+)', line)
                if capture:
                    image = subprocess.check_output([str(ADB), '-s', args.device, 'exec-out', 'screencap', '-p'], timeout=15)
                    (args.output / (capture.group(1) + '.png')).write_bytes(image)
                match = re.search(r'TV_SYSTEM_KEY=(\d+)', line)
                if match:
                    code = int(match.group(1))
                    if remote is not None:
                        remote.press(code)
                        source = 'emulator-grpc-evdev'
                    else:
                        adb('shell', 'input', 'keyevent', str(code))
                        source = 'android-shell-input'
                    if not keys and not args.allow_no_keys:
                        activity = adb('shell', 'dumpsys', 'activity', 'activities')
                        (args.output / 'first-key-activity.txt').write_text(activity)
                        window = adb('shell', 'dumpsys', 'window', 'windows')
                        (args.output / 'first-key-window.txt').write_text(window)
                        image = subprocess.check_output([str(ADB), '-s', args.device, 'exec-out', 'screencap', '-p'], timeout=15)
                        (args.output / 'first-key-screen.png').write_bytes(image)
                    keys.append({'code': code, 'source': source, 'success': True})
            result = process.wait()
        finally:
            if process.poll() is None:
                process.terminate()
                process.wait(timeout=15)
            (args.output / 'system-keys.json').write_text(json.dumps(keys, indent=2) + '\n')
    if result:
        raise SystemExit(result)
    if not keys and not args.allow_no_keys:
        raise SystemExit('No Android system keys were executed')


if __name__ == '__main__':
    main()
