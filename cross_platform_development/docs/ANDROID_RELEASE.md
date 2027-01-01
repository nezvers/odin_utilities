# Android release: AAB building and signing, automated

`cross_dev` builds a signed Android App Bundle (`.aab`, the upload format of Google Play) of a Karl2D program with two commands, on any computer that has the toolchain of `android toolchain --setup`. No phone is needed. The pieces are Odin's own `odin bundle android` (aapt2, the module zip), Google's bundletool (the `.aab`) and the JDK's `jarsigner` (signing and checking); `karl2d/build_android -aab` drives them.

## Steps

```
odin run tool/cross_dev -- android toolchain --setup --accept-licenses    # JDK, SDK, NDK, debug key (once per computer)
set CROSS_DEV_KEYSTORE_PASSWORD=<a long password>                         # PowerShell: $env:CROSS_DEV_KEYSTORE_PASSWORD = "..."; sh: export ...
odin run tool/cross_dev -- android release-key --keystore <file.keystore> --alias upload [--dname "CN=Name,O=Company,C=US"]   # once per app family
odin run tool/cross_dev -- android aab <karl2d program folder> --keystore <file.keystore> --alias upload -o:speed -define:NAME=value
```

- The first `aab` downloads bundletool (`<compilers>/bundletool/<version>/`, version and SHA-256 pinned in `android_sdk.odin`; `ODIN_ANDROID_BUNDLETOOL` names another jar). The `.aab` is written to `<program folder>/bin/android/<folder name>.aab`.
- Every `aab` ends with a check: `bundletool validate` accepts it and `jarsigner -verify` says "jar verified". A failed check fails the command (exit 1).
- Arguments that start with `-` after the folder go to the build (optimization, `-define:`, `-minimum-os-version:`, `-abis:<list>`); `-assets:<pattern>` puts files into the bundle. An `AndroidManifest.xml` in `<program folder>/android/` replaces the default one: that is where the package name (`applicationId`), `versionCode` (raise it for every upload) and `versionName` are set. The default manifest is for tests: its package is `com.karl2d.<folder name>`.

## The key (what a person must do)

- The password is only read from `CROSS_DEV_KEYSTORE_PASSWORD`. `keytool` takes it from the environment (`-storepass:env`), so it is never on the command line of `release-key`; `odin bundle` wants it as `-android-keystore-password:`, so during the few seconds of a build it is visible in the process list of the computer (a shared build server should not do this; use a CI secret and a private runner). Output that holds the password is masked.
- The key file stays outside every repository (the repository ignores nothing of it): `release-key` refuses to replace an existing file. Back up the file and the password: Google Play only takes updates signed by the same key, or by the upload key that was registered (with Play App Signing, Google holds the app signing key and the uploaded key can be reset through Google's support once).
- The debug key (`<compilers>/android/debug.keystore`, password `android`) is for APKs on a phone. An `.aab` signed with it is refused by Google Play.

## Not automated (the person does it)

- Uploading to Google Play (the console or its API with a service account) and the Play App Signing enrolment, the store listing, the privacy and data safety forms, the target API level Google requires for new uploads (`-minimum-os-version` is the lowest, the target comes from the manifest).
- Building APKs from the bundle to try the exact split a device gets: `java -jar bundletool-all-<version>.jar build-apks --bundle=<file.aab> --output=<out.apks> --ks=<keystore> --ks-key-alias=<alias> --connected-device`, then `install-apks --apks=<out.apks>`. `android apk` (the debug build) is the quicker loop.

## Where it lives

`AndroidBundletool`, `AndroidReleaseKeyMake`, `AndroidAabBuild`, `AndroidAabVerify` in `cross_platform_development/android_sdk.odin`; the commands in `tool/cross_dev/main.odin`; the `-aab` switch in the fork's `build_android` (Karl2D fork commit "build_android: -aab makes an Android App Bundle").
