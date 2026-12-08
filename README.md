# Star Power Salem

Star Power Salem is a Flutter Android app for a managed company fleet. Staff call assigned contacts using the device’s SIM. Administrators provision staff accounts, assign contact sheets, review device-reported call activity, and play or export matched recordings. This version uses Netlify Identity, Netlify Database (Postgres via Drizzle), and Netlify Blobs rather than Firebase or Supabase. The native Android integration is written in Kotlin. The public site provides onboarding and administrator invitation acceptance; operational data is available only through authenticated app routes.

## Prerequisites and local setup

1. Use Node.js 24 and Netlify CLI 27.17 or newer for the backend. Run `npm ci`, then `netlify dev --port 8889` from the repository root to work on the onboarding site and API against the linked project. Identity invitation and authentication flows need a deployed project; `netlify dev` does not emulate Identity.
2. For Android, install Flutter **3.32.8** (the reference toolchain), JDK 17, Android SDK Platform 35, Build Tools 35, and Android Platform Tools. Let Flutter install the NDK specified by its Gradle plugin, or install the same version with the SDK manager. Accept the SDK licenses with `flutter doctor --android-licenses`.
3. Run `cd mobile` and `flutter pub get`. Run `flutter run --dart-define=API_BASE_URL=https://your-project.netlify.app` on a development handset to iterate against a deployed API. Omit the override to use the configured Star Power Salem project. Only an HTTPS origin (no path) is accepted. Debug builds are for development only, not distribution.
4. Deploy the Netlify project through its normal pipeline; the checked-in migration supplies the database schema. For the first administrator, open Manage and search for 'Identity'. Keep registration invite-only, invite the administrator’s email, and assign the app-metadata role `admin`. The administrator follows the invite link to set their password, then selects **Admin** on the Android sign-in screen. Public sign-up does not confer access. Creating staff accounts does not grant Identity or administrator privileges.

## Managed rollout

1. Sign and distribute the app through the company’s approved managed installer. Confirm the installer supports allowlisting the restricted `READ_CALL_LOG` permission for this package and that the handset grants it. Sideloading an APK alone does not guarantee the permission. If distributing through Google Play, including any applicable private distribution channel, verify your eligibility and required permission declarations before rollout.
2. As an administrator, use **Staff → Create staff account**. Provide the staff member’s username and password securely. Use **Import contacts** to assign a CSV or the first sheet in an XLSX workbook with a contact-name header (**Name**, **Contact Name**, or **Full Name**) and a phone header (**Phone Number**, **Phone**, **Mobile**, **Mobile Number**, or **Contact Number**). Header case, spaces, underscores, and hyphens are ignored. Each successful import replaces only that person’s list and preserves call history. The limit is 10,000 rows and 2 MiB per import. Store phone numbers as text in Excel to preserve leading zeros, and use the country code as stored by the phone’s call log. Matching ignores punctuation and the `+` sign, not country-code differences. Duplicate numbers in one list are rejected.
3. On the staff phone, sign in and open **Device setup**. Review and grant the SIM call, call history, phone state, and notification disclosures as applicable. One-tap SIM calling works after `CALL_PHONE` is granted, even without call-history permission. The app makes no VoIP calls, but SIM carrier charges and Netlify plan limits still apply.
4. If the built-in Phone app saves supported recordings in an accessible folder, select that **specific** folder in the Android system picker. The app does not record calls, open Phone’s private storage, or recover recordings from before a shift. Only recordings from assigned, connected calls are eligible. The supported filename must contain the full phone digits as one run and the provider must supply a usable modification time. A file must stop changing and match exactly one call, and the call must match exactly one file. Candidates over 20 MiB, inaccessible files, and ambiguous matches are skipped. A handset that saves recordings under a contact name or in app-private storage is not a compatible recording source as shipped.
5. Ensure any required recording notice and consent are in place before starting sync. In **Device setup**, tap **Start shift sync**. The notification shows that sync is running and provides a stop action. A session runs for at most five hours, may end sooner due to system limits, and does not restart after sign-out, app termination, or reboot. Start a new shift from the app when needed. Network failures retry during the active shift; activity from outside a shift is not backfilled.
6. Test on each handset model and OS version intended for deployment. Verify outgoing connected and unanswered calls, incoming connected and missed calls, locked-screen sync, staff deactivation, folder revocation, and admin playback/download. Login credentials remain stored in Android encrypted preferences until the user signs out; staff sessions renew automatically and administrator Identity JWTs refresh using their refresh tokens. The dashboard shows app-initiated outgoing attempts right away and refreshes every eight seconds on the newest page. Incoming outcomes and durations appear after the Android log is written and synced; the app never treats `OFFHOOK` as proof the recipient answered. A call without a usable log stays unverified. Contact numbers are omitted from the staff workspace, but Android’s Phone UI and document picker are outside the app’s control.

There is no use of default-dialer privileges, microphone capture, `MANAGE_EXTERNAL_STORAGE`, or Accessibility services. The app targets API 35 as requested. Confirm current Android and distribution requirements again before wider rollout. The source does not guarantee hardware support, Play or Play Protect approval, carrier pricing, or perpetual free hosting.

## Admin reports

In **Admin → Activity**, select an individual staff member or **All staff**, choose a local-device date or date range, and use **Export / Download Report**. Excel (`.xlsx`), PDF (`.pdf`), and Word (`.docx`) reports include the matching summary statistics and all matching call rows. The app opens Android's native share/save sheet for the generated report.

## Generate a signed release APK and AAB

1. On the organization’s secured signing machine, create a unique keystore **once**; keep it outside the repository with a protected backup. Enter the passwords at the prompts:

   ```sh
   keytool -genkeypair -v -keystore "$HOME/star-power-release.jks" -storetype JKS \
     -keyalg RSA -keysize 4096 -validity 10000 -alias star-power-release
   ```

2. Create the ignored local file `mobile/android/key.properties`. Set `storeFile` to the absolute keystore path, `keyAlias` to the alias you created, and `storePassword` and `keyPassword` to the values you entered. Restrict file access, do not commit or share it, and preserve the organization’s signing key for future updates. Gradle refuses to build a release without a configured keystore.
3. Build both artifacts from `mobile/`. The APK installs directly on a supported device; the AAB is for a compatible managed distribution channel, not direct installation. Use the deployed production HTTPS origin if it differs from the app default.

   ```sh
   cd mobile
   flutter pub get
   flutter build apk --release
   flutter build appbundle --release
   ```

4. Verify both signatures **before** distribution. Compare the APK certificate digest with the organization’s trusted certificate, and retain that digest in the organization’s release records:

   ```sh
   "$ANDROID_HOME/build-tools/35.0.0/apksigner" verify --verbose --print-certs build/app/outputs/flutter-apk/app-release.apk
   jarsigner -verify build/app/outputs/bundle/release/app-release.aab
   ```

5. Give the verified `mobile/build/app/outputs/flutter-apk/app-release.apk` to the managed installer. The bundle is `mobile/build/app/outputs/bundle/release/app-release.aab`. Never distribute the debug build or an unsigned artifact. Increment the `+` build number in `mobile/pubspec.yaml` for subsequent releases.

No signed APK or AAB is included in the repository. The Android build and managed-handset checks must run on the signing machine. No recordings are made public, and a downloaded file leaves the app’s access control; choose a company-approved destination and set an organization-specific retention process before enabling recording uploads.

### Android references

- [Android `READ_CALL_LOG` permission](https://developer.android.com/reference/android/Manifest.permission#READ_CALL_LOG)
- [Storage Access Framework directory selection](https://developer.android.com/training/data-storage/shared/documents-files#grant-access-directory)
- [Foreground service timeouts](https://developer.android.com/develop/background-work/services/fgs/timeout)
- [Google Play SMS and Call Log permissions policy](https://support.google.com/googleplay/android-developer/answer/10208820)
- [Flutter Android deployment and signing](https://docs.flutter.dev/deployment/android)
