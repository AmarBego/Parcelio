# Mobile compatibility

The Android app and server are released separately. Compatibility depends on their shared API, not matching version numbers.

## Compatibility endpoint

Android checks `GET /api/compatibility` before pairing and during normal refreshes. The endpoint is public but remains behind any reverse-proxy access policy. It returns no household data.

Example:

```json
{
  "server_version": "0.4.0",
  "api_versions": [1],
  "features": {"android_push": 1, "android_alert_polling": 1},
  "minimum_android_build": null,
  "recommended_android_build": null
}
```

Rules for changing this response:

- Add fields without changing existing field types or meanings.
- Keep old numbered APIs available during a breaking transition when possible.
- Give optional features stable names and positive integer revisions.
- Use Android `versionCode` values for the optional build fields.
- Set a minimum build only when an older app cannot use the server safely.

Clients ignore fields and features they do not recognize. If the endpoint returns `404`, Android falls back to the original v1 API. An incompatible response does not erase the saved device connection.

## Pairing

Finish pairing with `POST /api/v1/session/exchange`. Send `code` and `verifier` in the JSON body. The server rejects them in the URL query so they do not appear in access logs.

## Current feature flags

| Flag | Meaning |
| --- | --- |
| `android_alert_polling` | Enables `GET /api/v1/notifications`. The first request establishes a cursor; later requests return only newer alerts. |
| `shared_pickup` | Adds pickup details and household pickup claims. A competing claim returns `409`. |
| `parcel_lookup` | Matches shared text against parcels visible to the signed-in member. |
| `split_orders` | Enables grouped boxes and order progress. |
| `household_follow_ups` | Enables dispatch, collection, recipient, and refund reminders. |
| `return_receipts` | Enables return handover dates and receipt access. |

Every authenticated response is still limited to the paired member’s account and parcel visibility.
