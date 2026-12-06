# Mobile compatibility

Android and the server ship independently. A release version tells you what is installed. It does not decide if a connection works.

`GET /api/compatibility` is a stable JSON endpoint outside the numbered APIs. It returns no household information, requires no device token, and keeps any existing reverse-proxy access policy in effect. It is safe to call before pairing. The server sends `Cache-Control: private, no-store`.

```json
{
  "server_version": "0.4.0",
  "api_versions": [1],
  "features": {"android_push": 1, "android_alert_polling": 1},
  "minimum_android_build": null,
  "recommended_android_build": null
}
```

- Keep this route available even if a numbered API is retired. Add fields without changing the meaning or type of existing ones. Clients ignore fields and feature names they do not recognize.
- `api_versions` lists the complete numbered APIs the server supports. Compatible additions belong in the existing API. Introduce a new number for breaking changes and keep the previous API available during the transition when possible.
- Give optional features stable names and positive integer revisions. A missing feature is unsupported. The presence of `android_push` means the server can register Android devices, not that the operator has configured Web Push. The paired session still reports whether push is configured.
- The optional build fields are Android's integer `versionCode` values. Leave them unset for ordinary releases. Set a recommendation only when an older client would miss an advertised feature. Require a newer build only when the current client cannot safely use the server. These are compatibility hints, not authorization rules. APKs published before this endpoint do not read them.

Android checks on connection, after proxy sign-in when needed, and when refreshing the shipment overview. A `404` on the compatibility route falls back to the original v1 API and its known features. A proxy sign-in challenge is not treated as a legacy server or a compatibility failure. An incompatible server does not revoke a saved device session. The corresponding app and server versions are available in Settings when the server reports them.

To finish pairing, send `code` and `verifier` in the JSON body of `POST /api/v1/session/exchange`. The server rejects either field in the URL query, where it could be recorded in access logs.

`android_alert_polling` enables the authenticated `GET /api/v1/notifications` feed. A request without an `after` cursor returns an empty batch and the current cursor. Later requests pass that cursor to get only newer alerts. The response has a `cursor` and an `alerts` array with `id`, `parcel_id`, `body` and an optional shipment `title`. Older apps can ignore the title. Parcelio considers at most the 100 most recent eligible events from the last 24 hours and sends at most one alert per parcel in a batch. Preferences and parcel visibility are checked when the feed is read.

Servers advertising `shared_pickup: 1` return an optional `pickup` object on the parcel detail response. Household members can use PUT or DELETE on `/api/v1/parcels/:id/pickup-claim` to claim or release their own pickup. A competing claim returns 409. Pickup codes are available on the authenticated detail response.

The current v1 API advertises `parcel_lookup`, `split_orders`, `household_follow_ups` and `return_receipts` independently. A device token scopes parcel lookups, follow-ups and receipt access to its household member. Reminder polling uses its own cursor. An initial request establishes the baseline, and later requests return eligible reminders for that member.
