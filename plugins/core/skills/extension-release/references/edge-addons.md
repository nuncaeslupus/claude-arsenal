# Microsoft Edge Add-ons (Update API v1.1)

Edge takes the **Chrome zip unchanged** (same Chromium manifest); no separate
build. Base `https://api.addons.microsoftedge.microsoft.com/v1/products/$EDGE_PRODUCT_ID`.
`EDGE_PRODUCT_ID` is the Partner Center product id (a GUID), not the public
store id.

## First submission is manual

The API only updates an extension that already exists. The first version:
register at Partner Center (Microsoft account, free), **Create new extension**,
upload the Chrome zip, fill Availability, Properties, Privacy and Store
listing, tick the certification statements, Publish. After it is live:
Partner Center → **Publish API** → enable the new experience → **Create API
credentials** gives `EDGE_CLIENT_ID` and `EDGE_API_KEY` (the key expires;
the page shows when).

## Upload, publish, check

Both POSTs answer `202` with the operation id at the end of `Location`;
poll its status until it is no longer `InProgress` (`Succeeded` or `Failed`,
with `errors`).

```bash
H=(-H "Authorization: ApiKey $EDGE_API_KEY" -H "X-ClientID: $EDGE_CLIENT_ID")
B="https://api.addons.microsoftedge.microsoft.com/v1/products/$EDGE_PRODUCT_ID/submissions"
OP=$(curl -s -D - -o /dev/null -X POST "${H[@]}" -H 'Content-Type: application/zip' \
  --data-binary @ext-chrome.zip "$B/draft/package" | grep -i '^location' | tr -d '\r' | awk -F/ '{print $NF}')
curl -s "${H[@]}" "$B/draft/package/operations/$OP"   # repeat while InProgress
OP=$(curl -s -D - -o /dev/null -X POST "${H[@]}" -H 'Content-Type: application/json' \
  -d '{"notes":"Update; see the first submission for test steps."}' "$B" \
  | grep -i '^location' | tr -d '\r' | awk -F/ '{print $NF}')
curl -s "${H[@]}" "$B/operations/$OP"                 # repeat while InProgress
```

`notes` go to the certification reviewers, not the listing.

## Limits

- No API for the listing (description, search terms, images): Partner
  Center only. A repo may script that dashboard with its own tool.
- Listing text must not name another browser (Edge policy 1.1.2); a
  description copied from the Chrome listing often does.
- Certification takes up to 7 business days; `Succeeded` on publish means
  submitted, not live.
