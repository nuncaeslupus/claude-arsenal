---
name: extension-release
description: Publishes a browser extension version to the Chrome Web Store, Edge Add-ons and Firefox Add-ons (AMO) via their APIs. Use when the user wants an extension released to the stores. Not for PyPI or building the extension.
argument-hint: "[chrome|edge|firefox|all]"
user-invocable: true
metadata:
  section: extension
---

# extension-release

Takes a built, version-bumped browser extension to the Chrome Web Store (CWS),
Microsoft Edge Add-ons and addons.mozilla.org (AMO): pre-flight, package,
upload, submit, verify.

CANARY: extension-release-loaded-2026-12-12-96b9ba4f-326adaa6714c33ea

## When to load

Load when an extension version is being submitted, or its store submission
fails. Building the extension is the repo's own build; production sign-off of
the change belongs to `ship`; Python packages belong to `pypi-release`.

## Steps

1. **Pre-flight.** Read the repo's own release doc first (`docs/**/releas*`,
   `CONTRIBUTING`), it wins over this list. Confirm the merged default branch
   is what ships, the manifest `version` is higher than the store's current
   one (every store rejects an equal or lower version), and every file that
   carries the version agrees.
2. **Package.** Run the repo's package script. Edge takes the Chrome zip
   unchanged. Firefox needs a separate zip
   when the manifest differs (`browser_specific_settings.gecko.id` must be
   set before the first AMO upload) and, if the code is bundled or minified,
   a **source zip** with build instructions a reviewer can reproduce.
3. **Listing text.** Copy the last approved listing and change only the
   version notes. Run the repo's keyword check if it has one; see
   [store-review.md](references/store-review.md) before rewording anything.
4. **Upload and submit**, per store. Load [amo.md](references/amo.md) when
   submitting to Firefox (`web-ext sign --channel listed`), and
   [chrome-web-store.md](references/chrome-web-store.md) when submitting to
   Chrome (API v2 `upload` then `publish`), and
   [edge-addons.md](references/edge-addons.md) when submitting to Edge (the
   first version is a manual Partner Center submission; the API only updates).
5. **Verify.** Read each store's status back (AMO version status, CWS
   `fetchStatus`, Edge publish operation) and report the submitted version
   and its review state;
   "uploaded" is not "submitted".
6. **Post-release.** Tag `v<version>` and create the forge release with the
   zips attached, if the repo does that.

## Credentials

Never commit them; take them from the environment or a secret store.

| Store | What | Where the user gets it |
|---|---|---|
| AMO | JWT issuer + secret (`WEB_EXT_API_KEY`, `WEB_EXT_API_SECRET`) | addons.mozilla.org/developers/addon/api/key/ |
| CWS | OAuth client id + secret + refresh token, or a service account; publisher id; item id | Google Cloud console; dashboard Account / Publisher settings |
| Edge | `EDGE_CLIENT_ID`, `EDGE_API_KEY` (expires), `EDGE_PRODUCT_ID` | Partner Center → Publish API, after the first version is live |

Generating any of them is creating an access key: ask the user first.
If none exist and the user is in a hurry, the manual dashboard upload is a
few minutes; offer it rather than stalling.

## Gotchas

- **Browser automation cannot drive the CWS dashboard.** Chrome refuses to
  script `chrome.google.com/webstore` and `chromewebstore.google.com` ("the
  extensions gallery cannot be scripted"), screenshots included, and a
  desktop app's built-in browser pane will not load it. This holds on the
  user's own machine too. Use the API, desktop-level computer use, or hand
  the user the zip and the exact listing text.
- **Automation cannot hand a local zip to a store's upload form.** A browser
  driven from a remote sandbox has no access to the sandbox's files, the AMO
  developer hub's CSP blocks fetching the zip from another origin, and
  `window.open` without a user gesture is blocked. Use the API.
- **The Firefox add-on id is permanent.** Before uploading, read the live
  listing's `guid` (`GET addons/addon/<slug>/`, or the author search) and
  compare it with `browser_specific_settings.gecko.id`. A different id makes
  AMO answer 404 on the existing listing, and a new submission would create a
  second add-on and cut every existing user off from updates.
- **Sandbox blocked from a store's API host?** The AMO API sends CORS headers,
  so a script in any page of the user's browser can call it: fetch the zips
  from a CORS-enabled URL, sign the JWT with WebCrypto HMAC, POST the upload.
  Ask the user first; it handles their API secret in their browser.
- **Some sandboxed sessions cannot push tags or create releases.** Check
  before promising step 6; otherwise give the user the exact `git tag` /
  release command.
- **A listing rejection does not need a new package.** Fix the text and
  resubmit the same version.
- **Neither the CWS nor the Edge API edits listing text or images.**
  Edge's listing must not name another browser, so check text copied from
  Chrome.
- **CWS API publishes with the dashboard's current visibility** and cannot
  create an item or edit listing text, privacy fields or screenshots; those
  stay in the dashboard.
