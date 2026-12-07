# TapGuard — runtime secrets & rotation runbook

Every credential TapGuard needs at runtime lives **outside** version control. This document lists what is tracked, what is not, and how to rotate a leak without losing history.

## What is tracked

| File | Contains | Why it is safe |
|---|---|---|
| `.env.example` | Every key name with an empty value | Templates carry no secrets |
| `firebase_options.dart` | Firebase API key + app id + project id | These are *client* identifiers, not credentials. They are safe to ship inside the APK — the real protection is the Firestore security rules + the Android app signature |
| `functions/index.js` | Cloud Function source | Reads its credentials from disk at runtime |

## What is never tracked

| File | Why | How to obtain it |
|---|---|---|
| `.env` | SMTP, OneSignal and Firebase runtime secrets | `cp .env.example .env` and fill it in |
| `android/app/google-services.json` | Contains the Android API key | Firebase Console → Project settings → your app |
| `functions/service-account.json` | **Full project admin access** — a service account key can read and write every document in the project | Firebase Console → Project settings → Service accounts → Generate key |

All three are covered by `.gitignore`. `git check-ignore -v <file>` confirms it.

## If a secret leaks

1. **Rotate it at the source first.** Generating a new key does not remove the old one from git history.
2. **Rotate the credential**, not just the file:
   - Maileroo SMTP → new password in the Maileroo dashboard
   - OneSignal → new app id / API key in the OneSignal dashboard
   - Firebase Admin SDK → **revoke the service account key** in the Google Cloud console, then generate a replacement
3. **Rewrite the history** so the old value is gone:
   ```bash
   git filter-repo --invert-paths --path .env --path functions/service-account.json \
                   --path android/app/google-services.json
   git push --force --mirror
   ```
   Every collaborator must then `git fetch && git reset --hard origin/main`.
4. **Tell people.** A leaked service-account key means full Firestore access — treat it as a data breach, not a lint error.
5. **Re-verify the app boots** — `flutter analyze && flutter test`, then a debug run with the new `.env`.

## Rotation without rewriting history

If a secret was never committed (the common case — a developer's local `.env` leaked, say), rotation is enough:

1. Update the value at the provider.
2. Update your local `.env`.
3. Restart the app. `flutter_dotenv` reads the file at boot, so a hot reload is not enough.

## Access model in production

- **Firestore** — the security rules restrict reads and writes to the authenticated user's own documents and their contacts' shared session data.
- **Cloud Functions** — `functions/index.js` uses the Admin SDK, which bypasses those rules by design. That is why the service-account key is the single most dangerous file in the repo.
- **Contacts** — a trusted contact can read the sharer's live session; nothing else is shared. Emergency contacts are flagged separately in the UI.

## Reporting a vulnerability

Open a private security advisory on the repository rather than a public issue.
