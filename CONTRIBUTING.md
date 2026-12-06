# Contributing

Parcelio has a Phoenix server and an Android app in `parcelio_app/`. You can work on either one independently.

Run `just` at the repository root to see the available commands.

## Server

You need:

- Elixir 1.20.5;
- Erlang/OTP 29;
- Docker with Compose;
- `just`, Git, and a C build toolchain.

Start the development server:

```sh
just dev
```

For a new database, create the first administrator in another terminal:

```sh
just setup-admin
```

Run the server checks before submitting changes:

```sh
just check
```

## Android

You need a full JDK, the Android SDK command-line tools, the platform used by `compileSdk`, and ADB for physical-device testing.

Set `ANDROID_HOME` and accept the SDK licenses:

```sh
sdkmanager --licenses
```

Build and test:

```sh
just android-build
just android-check
```

The debug APK is written to:

```text
parcelio_app/app/build/outputs/apk/debug/app-debug.apk
```

To install it on a connected phone:

```sh
adb devices
just android-debug
```

To connect the phone to the local server over USB:

```sh
adb reverse tcp:4017 tcp:4017
```

Then use `http://127.0.0.1:4017` in the debug app.

### Windows and WSL2

Keep the repository, JDK, SDK, and Gradle inside WSL. Use Windows ADB for the phone:

```powershell
scoop install adb
```

From WSL:

```sh
adb.exe devices
just android-debug
```

The `justfile` handles Windows APK paths. Set `ADB` if you need another executable. USBIPD is not required.

## Project rules

- Keep changes focused.
- Reuse existing contexts and components.
- Keep tracking, authorization, scheduling, and assessment logic on the server.
- Avoid dependencies that do not earn their cost.
- Preserve account and household privacy.
- Add tests for behavior changes.
- Check light and dark themes after interface changes.

Use fictional data in tests, screenshots, and bug reports. Never commit credentials, real tracking numbers, local configuration, or database files.

Discuss large architectural changes in an issue before starting. Report vulnerabilities privately through [SECURITY.md](SECURITY.md).

## Releases

A version tag publishes the server image and release notes. Android is built and signed only when Android files changed since the previous published APK.

For an Android release, update `versionCode` and set `versionName` in `parcelio_app/app/build.gradle.kts` to the tag without the leading `v`. Leave both unchanged for a server-only release.

Update the server badge and Compose image tag in the README for every release. Update the Android badge and APK link only when publishing a new APK.

Keep the [mobile compatibility contract](docs/mobile-compatibility.md) stable while server and Android versions differ.
