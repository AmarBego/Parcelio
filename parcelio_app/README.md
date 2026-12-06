# Parcelio for Android

Parcelio for Android connects to your own Parcelio server. It is not a standalone tracking service.

Download the signed APK from [GitHub Releases](https://github.com/AmarBego/Parcelio/releases/latest). Official releases install over earlier official releases without losing the saved connection.

The app can:

- browse, add, refresh, and share parcels;
- accept tracking links and delivery messages from Android’s share menu;
- keep pickup codes available offline;
- manage split orders, returns, and household follow-ups;
- attach a return receipt from Photos;
- send background alerts without Firebase.

Use **Settings → App & server → Check for updates** to check the installed app and connected server.

## Connect

The easiest method starts in the Parcelio web app:

1. Open **Settings → Devices → Connect a phone**.
2. Scan the QR code with Parcelio on Android. On the same phone, use **Open this server in Parcelio** instead.
3. Confirm the hostname shown by Android.
4. Check that the device code matches in the app and browser.
5. Approve the account and select **Open Parcelio for Android**.

You can also enter the server’s HTTPS address manually.

Each phone connection belongs to one household member and lasts 90 days. Pair again after it expires.

**Disconnect** always removes the account from the phone. If the server was offline, also revoke the stale device entry under **Settings → Devices → Manage Android sessions** when the server returns. Use the same page to revoke a lost phone.

## Cloudflare Access

If the Parcelio hostname is behind Cloudflare Access:

1. Enable Managed OAuth and dynamic client registration on the Access application.
2. In Android, open **Cloudflare setup help**.
3. Copy the exact callback shown there into **Allowed redirect URIs** in Cloudflare.

The usual callback is:

```text
io.github.amarbego.parcelio:/access
```

Some Access configurations need a callback with an issuer-specific suffix. Always use the value shown by the app.

In the Access application editor, **Additional settings → OAuth** opens the Managed OAuth settings. Keep the existing Access policy and Parcelio sign-in. Android first signs in through Access, then asks the user to approve the Parcelio device.

The stock app uses a private callback scheme so it can connect to any self-hosted domain. Android may offer another installed app that claims the same scheme; choose Parcelio. PKCE prevents another app from redeeming the intercepted code without the verifier held by Parcelio.

Parcelio’s own [OpenID Connect sign-in](../docs/single-sign-on.md) is separate from Cloudflare Access.

## Notifications

Open **Settings → Shipment notifications** and choose one delivery method.

### Background checks

Android asks your Parcelio server for alerts about every 15 minutes. This needs no distributor, Firebase, or Web Push setup.

Android may delay work while the phone is idle or Parcelio is battery-restricted. Force-stopping the app pauses checks until you open it again. **Last automatic check** shows when scheduled work last ran.

### UnifiedPush

UnifiedPush can deliver alerts sooner. It needs:

- [Web Push configured on the server](../docs/web-push.md);
- a UnifiedPush distributor installed on the phone.

Choose the distributor under **Shipment notifications**.

If its endpoint uses a hostname Parcelio does not already allow, add that exact hostname to `WEB_PUSH_EXTRA_HOSTS` on the server. Separate multiple names with commas.

## Offline pickup codes

On a parcel you own, choose **Save for offline pickup**. The app encrypts the code and collection point on this phone.

Open **Saved pickup codes** from the overview, even in airplane mode. The saved card is removed when:

- its collection date ends;
- seven days pass;
- you sign out;
- a later sync confirms collection.

## Build the app

Install JDK 17, Android SDK Platform 36, and Build Tools 36.0.0. Open this directory in Android Studio or use the Gradle wrapper:

```sh
./gradlew :app:testDebugUnitTest :app:lintDebug :app:assembleDebug
```

The debug APK is written to `app/build/outputs/apk/debug/app-debug.apk`.

For emulator development, the debug build accepts `http://localhost` through `adb reverse` and `http://10.0.2.2`. Release builds require HTTPS.

To build and sign a release APK:

```sh
./gradlew :app:assembleRelease
"$ANDROID_HOME/build-tools/36.0.0/apksigner" sign --ks "$SIGNING_KEYSTORE" \
  --out parcelio.apk app/build/outputs/apk/release/app-release-unsigned.apk
"$ANDROID_HOME/build-tools/36.0.0/apksigner" verify --verbose parcelio.apk
```

Keep the signing key. Android requires the same key to install future updates over the existing app.
