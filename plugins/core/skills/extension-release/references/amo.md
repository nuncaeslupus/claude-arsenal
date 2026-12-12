# Firefox Add-ons (AMO)

## web-ext sign (preferred)

```bash
npx web-ext sign \
  --source-dir dist/firefox \
  --channel listed \
  --upload-source-code dist/yourext-vX.Y.Z-source.zip \
  --amo-metadata amo-metadata.json \
  --approval-timeout 0
# env: WEB_EXT_API_KEY, WEB_EXT_API_SECRET
```

- `--channel listed` adds a version to the existing public listing (or creates
  one). `unlisted` is self-distribution and returns a signed `.xpi`.
- `--approval-timeout 0` returns once submitted; listed review can take days,
  so do not wait on it.
- `--amo-metadata` is required only for the first listed version
  (`summary`, `categories`, `version.license`); later versions may pass
  `{"version": {"release_notes": {"en-US": "..."}}}` for the notes.
- `--source-dir` must be the built extension directory, not the repo root.

## Raw API (v5)

Base `https://addons.mozilla.org/api/v5/`, auth header
`Authorization: JWT <token>`, a HS256 JWT signed with the secret, claims
`iss` (issuer), `jti` (random), `iat`, `exp` (at most 5 minutes later).

1. `POST addons/upload/` multipart `upload=@ext.zip`, `channel=listed` → `uuid`.
2. Poll `GET addons/upload/<uuid>/` until `processed`; read `validation` errors.
3. `POST addons/addon/<guid-or-slug>/versions/` JSON `{"upload": "<uuid>"}`.
4. `PATCH addons/addon/<id>/versions/<version-id>/` multipart `source=@src.zip`
   and `release_notes`.
5. `GET addons/addon/<id>/versions/<version-id>/` → `file.status`.

## Pitfalls

- Linter warnings about `innerHTML` and bundled libraries are expected;
  errors block the upload.
- Without source code for minified bundles, review stalls or rejects.
- `strict_min_version` too low for an API you use is a linter error.
