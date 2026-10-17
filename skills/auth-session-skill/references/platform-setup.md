# Platform setup

## Android

- **minSdk 24** is required by flutter_secure_storage 11 (Flutter 3.35+ already requires it).
- **Backups.** Values are encrypted with a key in the Android Keystore, and that key is never backed up. If Auto Backup restores the encrypted values to a new install, they can't be decrypted (`InvalidKeyException: Failed to unwrap key`). Pick one fix:

**A. Disable backup** (simplest; recommended by the plugin):

```xml
<!-- android/app/src/main/AndroidManifest.xml -->
<application
    android:allowBackup="false"
    android:fullBackupContent="false"
    ...>
```

**B. Keep backup for other data, but exclude the secure storage files:**

```xml
<!-- AndroidManifest.xml -->
<application
    android:fullBackupContent="@xml/backup_rules"
    android:dataExtractionRules="@xml/data_extraction_rules"
    ...>
```

```xml
<!-- android/app/src/main/res/xml/data_extraction_rules.xml (Android 12+) -->
<data-extraction-rules>
    <cloud-backup>
        <exclude domain="sharedpref" path="FlutterSecureStorage.xml" />
        <exclude domain="sharedpref" path="FlutterSecureStorageConfiguration.xml" />
    </cloud-backup>
    <device-transfer>
        <exclude domain="sharedpref" path="FlutterSecureStorage.xml" />
        <exclude domain="sharedpref" path="FlutterSecureStorageConfiguration.xml" />
    </device-transfer>
</data-extraction-rules>
```

```xml
<!-- android/app/src/main/res/xml/backup_rules.xml (Android 11 and below) -->
<full-backup-content>
    <exclude domain="sharedpref" path="FlutterSecureStorage.xml" />
    <exclude domain="sharedpref" path="FlutterSecureStorageConfiguration.xml" />
</full-backup-content>
```

These are the default file names. If you set `storageNamespace`, the names change, so check the plugin's README for the version you use. With B, the install marker (`SharedPreferencesAsync` keeps it in DataStore) **is** restored but the secure values aren't. The result is an empty secure storage, which means signed out. That's correct.

Either way, `SecureStorage.read` still catches `PlatformException` and wipes, as a last line of defense.

- **Biometric-protected values:** use `AndroidOptions.biometric(...)` and `requireBiometricsPerOperation` (11.2+) only for secrets that need a prompt on every read. Don't use it for API tokens read on every request.

## iOS

- Use `KeychainAccessibility.first_unlock_this_device` (see SKILL.md rule 3). Since 11.2, reads also find items saved under a different accessibility level, so changing the option doesn't lose existing tokens. A write of an existing key goes through `SecItemUpdate`, which only replaces the value, though. So for an app already in the store that used another level, migrate once explicitly (read, `delete`, `write`) and verify it on a device. Don't assume a plain write changes the level.
- `synchronizable: false` (the default). Never sync auth tokens through iCloud Keychain.
- **App extensions / shared Keychain** (widgets, notification service extension reading the token): set `groupId` in `IOSOptions`, and add the group under `keychain-access-groups` in the Runner (and extension) entitlements. With a wrong group, writes appear to succeed but store nothing.
- The reinstall wipe works because `deleteAll()` deletes this app's Keychain items, while uninstalling only deletes UserDefaults. Items in a **shared access group** survive while another app in the group is installed. Decide on purpose whether those should be wiped too.

## macOS

Add Keychain Sharing to **both** `macos/Runner/DebugProfile.entitlements` and `Release.entitlements`:

```xml
<key>keychain-access-groups</key>
<array/>
```

Use the same accessibility options as iOS (`MacOsOptions`).

## Web

Values live in `localStorage`, wrapped with a WebCrypto key that's also stored in the browser. That's obfuscation, not protection against XSS. For web builds, prefer **httpOnly, Secure, SameSite cookies** set by the backend for the refresh token, and keep only a short-lived access token in memory. The marker logic is harmless there (localStorage and prefs are cleared together).

## Windows / Linux

- Windows uses the Credential Manager (plus an encrypted file for large values).
- Linux needs `libsecret` installed (`libsecret-1-dev` to build, `libsecret-1-0` at runtime) and a running Secret Service (gnome-keyring / KWallet). In CI and headless environments, reads fail. Treat that like an unreadable value (signed out).
