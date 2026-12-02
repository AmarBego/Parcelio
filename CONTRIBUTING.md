# Contributing

Parcelio consists of an Elixir/Phoenix server and a native Android client in `parcelio_app/`. They can be developed independently.

Run `just` from the repository root to list the available development commands.

## Backend

### Requirements

- Elixir 1.20.5
- Erlang/OTP 29
- Docker with Compose
- [just](https://github.com/casey/just)
- Git and a native C build toolchain

Use the specified Elixir and Erlang versions. Older versions are not supported. Distribution-provided packages may be outdated; use a version manager such as [mise](https://mise.jdx.dev/) or [asdf](https://asdf-vm.com/) if necessary.

Verify your installation with `elixir --version`.

### Getting started

```sh
just dev
```

For a fresh database, generate an administrator setup link in another terminal:

```sh
just setup-admin
```

Run the backend checks before submitting changes:

```sh
just check
```

## Android

The Android client uses Kotlin and Jetpack Compose. Android Studio is optional; the included Gradle wrapper is sufficient.

### Requirements

- Full Java JDK, including `javac` (JDK 25 was used during development)
- [Android SDK command-line tools](https://developer.android.com/studio#command-line-tools-only)
- Android SDK platform matching the project's `compileSdk`
- ADB for physical device testing
- `just`

Configure `ANDROID_HOME` to point to your Android SDK installation and accept the SDK licenses:

```sh
sdkmanager --licenses
```

### Build and test

```sh
just android-build
just android-check
```

The debug APK is generated at:

`parcelio_app/app/build/outputs/apk/debug/app-debug.apk`

### Physical device

Enable USB debugging on your Android device, connect it, and verify that ADB recognizes it:

```sh
adb devices
```

Build and install the debug application:

```sh
just android-debug
```

### Windows and WSL2

Keep the repository, JDK, Android SDK, and Gradle inside WSL. Use Windows ADB for communication with the physical device.

Install ADB on Windows, for example through Scoop:

```powershell
scoop install adb
```

From WSL, verify the connection:

```sh
adb.exe devices
just android-debug
```

The justfile detects Windows ADB and handles APK path conversion. Set `ADB` explicitly if you need to select a different executable.

USB passthrough through USBIPD is not required.

For optional device mirroring, install [scrcpy](https://github.com/Genymobile/scrcpy) on Windows:

```powershell
scoop install scrcpy
```

Launch it from WSL with `scrcpy.exe`.

### Local server

To connect a physical device to the local development server over USB, use ADB reverse forwarding:

```sh
adb reverse tcp:4017 tcp:4017
```

On WSL, use `adb.exe` instead.

Configure the debug client to connect to `http://127.0.0.1:4017`. Alternatively, connect it to an existing Parcelio installation over HTTPS.

When using Windows ADB, the WSL development server must also be reachable through Windows localhost.

## Changes

Keep changes focused and consistent with the existing architecture.

- Reuse existing application contexts and components.
- Keep tracking, authorization, scheduling, and assessment logic on the server.
- Avoid unnecessary dependencies and infrastructure.
- Preserve household privacy and account isolation.
- Include tests for behavioral changes.
- Check both light and dark themes when changing the interface.

Use fictional shipment data in tests, screenshots, and bug reports. Do not commit credentials, tracking numbers, local configuration, or database files.

For significant architectural changes, open an issue before starting implementation.

Security vulnerabilities should be reported privately according to [SECURITY.md](SECURITY.md).

## Releases

Version tags publish the server image and GitHub release notes. Actions builds and signs an Android APK only if a commit since the last published APK touched `parcelio_app/`. When preparing an Android release, increase the version code and set the version name in `parcelio_app/app/build.gradle.kts` to match the new tag without the `v`. Leave both values unchanged for server-only releases.

Update the Server badge and its link in the README alongside the Compose image tag. Update the Android APK badge and download link only for releases that include a new APK. The badge graphics are in `docs/badges/`.

Keep the [mobile compatibility contract](docs/mobile-compatibility.md) stable as those release numbers diverge.
