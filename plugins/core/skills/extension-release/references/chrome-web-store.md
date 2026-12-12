# Chrome Web Store (API v2)

Base `https://chromewebstore.googleapis.com`, scope
`https://www.googleapis.com/auth/chromewebstore`. The developer account needs
2-step verification. IDs: publisher id (dashboard Publisher settings), item id
(32 characters, the item's Package tab).

## Token

OAuth client (Desktop type) + refresh token from the OAuth Playground with
that scope, or a service account added to the publisher in the dashboard:

```bash
ACCESS=$(curl -s https://oauth2.googleapis.com/token \
  -d client_id="$CWS_CLIENT_ID" -d client_secret="$CWS_CLIENT_SECRET" \
  -d refresh_token="$CWS_REFRESH_TOKEN" -d grant_type=refresh_token | jq -r .access_token)
```

## Upload, publish, check

```bash
ITEM="v2/publishers/$CWS_PUBLISHER_ID/items/$CWS_ITEM_ID"
curl -s -X POST -H "Authorization: Bearer $ACCESS" -T ext-chrome.zip \
  "https://chromewebstore.googleapis.com/upload/$ITEM:upload"
curl -s -H "Authorization: Bearer $ACCESS" \
  "https://chromewebstore.googleapis.com/$ITEM:fetchStatus"   # repeat while IN_PROGRESS
curl -s -X POST -H "Authorization: Bearer $ACCESS" \
  "https://chromewebstore.googleapis.com/$ITEM:publish"
```

Other calls: `:cancelSubmission`, `:setPublishedDeployPercentage`
(`{"deployPercentage": N}`, items over 10,000 weekly users only).

## Limits

- Cannot create an item; the first version and the Store listing / Privacy
  tabs are dashboard-only, so listing text ("What's new") is a manual step.
- Upload fails unless the manifest version increased.
- If visibility was changed in the dashboard, publish once manually there
  before the API will publish.
- The v1 API (`googleapis.com/chromewebstore/v1.1`) still accepts the same
  tokens; prefer v2.
