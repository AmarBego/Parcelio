# Parcelio for Android

Get the official signed APK from [GitHub Releases](https://github.com/AmarBego/Parcelio/releases/latest). GitHub Actions builds and signs it on version tags. Install official APKs over previous official releases to keep your connection and settings.

In **Settings → App & server**, tap **Check for updates**. If a newer signed Android release is available, tap **Download** to get its APK. Otherwise, the app shows that your installed version is up to date. Android asks before installing the download.

Native companion for a self-hosted Parcelio instance. Browse active, delivered, and archived shipments, read carrier scans, add private or shared shipments, and request tracking refreshes.

Share a tracking link or selected text into Parcelio from Android’s share menu. Review the number in **Add parcel** and choose whether to share it with the household.

## Connect

Use a Parcelio server built from a revision that includes the Android API. The app shows an error if the configured server predates the API.

1. Open the Android app and enter your instance’s HTTPS address.
2. Read the device code on the phone and continue to the browser. Sign in to Parcelio, check the displayed account and matching device code, then approve the connection.
3. Select **Open Parcelio for Android** on the approval page.

Each connection belongs to one household member and expires after 90 days. Sign in again to pair a device when its session expires. Disconnect removes the account from the phone even when your server is offline. If the phone could not contact the server, revoke its session from a browser. To revoke a lost device, open the web app and go to **Settings → Devices → Manage Android sessions**.

### Cloudflare Access

For a Cloudflare Access-protected hostname, enable Managed OAuth and dynamic client registration on the Access application. Add the exact callback shown in **Cloudflare setup help** to **Allowed redirect URIs**. It is `io.github.amarbego.parcelio:/access` when the authorization server supplies its issuer in the callback. Otherwise the app appends a per-issuer suffix to that URI. Older registrations are renewed on the next browser sign-in. Keep the existing Access policies and the Parcelio sign-in. The Android app opens the browser for Access and then for Parcelio device approval. [Cloudflare Managed OAuth](https://developers.cloudflare.com/cloudflare-one/access-controls/applications/http-apps/managed-oauth/)

The stock Android app uses a private URI scheme so it can connect to independently hosted Parcelio domains. Android can offer another installed app that declares that scheme. Choose Parcelio when returning from the browser. Redeeming either authorization code requires the verifier held by the initiating app. A custom distribution with a fixed callback domain can use verified HTTPS App Links by associating its signing certificate and domain. [Android App Links](https://developer.android.com/training/app-links/about)

In the Access application editor, open **Additional settings** and select **OAuth** to jump to **Managed OAuth**. If registration fails, tap **Cloudflare setup help** in Parcelio to see the dashboard steps and copy the callback. Dashboard steps updated 2 December 2026.

[Parcelio single sign-on](../docs/single-sign-on.md) is optional and does not replace the Access session.

### Notifications

Open **Settings → Shipment notifications** in the Android app. Choose one delivery mode per phone and allow notifications when Android prompts you.

- **Background checks** need no distributor, Firebase, or Web Push configuration. Android schedules a check every 15 minutes, but may run it later while the phone is idle or Parcelio is battery-restricted. Force-stopping Parcelio pauses checks until you open it again. **Last automatic check** in the app distinguishes scheduled checks from opening the app or tapping **Check now**. The mode won't replay alerts from before it was enabled.
- **UnifiedPush** requires [Web Push on the server](../docs/web-push.md) and a [UnifiedPush distributor](https://unifiedpush.org/users/distributors/) on the phone. Choose the distributor under **Shipment notifications**.

If the distributor uses a host outside Parcelio’s built-in push hosts, add its endpoint hostname to `WEB_PUSH_EXTRA_HOSTS` on the server. Use exact hostnames separated by commas. Parcelio uses the same notification preferences for web and Android delivery.

## Build

Use JDK 17 and install Android SDK Platform 36 and Build Tools 36.0.0. Open this directory in Android Studio or run the Gradle wrapper from here.

```sh
./gradlew :app:testDebugUnitTest :app:lintDebug :app:assembleDebug
```

The debug APK is at `app/build/outputs/apk/debug/app-debug.apk`. For emulator testing, the debug app also accepts `http://localhost` through `adb reverse`, or the emulator host address at `http://10.0.2.2`. Release builds use HTTPS.

To make a release APK, build and sign it with your Android release keystore.

```sh
./gradlew :app:assembleRelease
"$ANDROID_HOME/build-tools/36.0.0/apksigner" sign --ks "$SIGNING_KEYSTORE" \
  --out parcelio.apk app/build/outputs/apk/release/app-release-unsigned.apk
"$ANDROID_HOME/build-tools/36.0.0/apksigner" verify --verbose parcelio.apk
```

Keep the signing key to install updates over existing copies of the app. The Android build is independent of the Parcelio container build.
