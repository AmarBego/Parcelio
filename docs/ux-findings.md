# Product notes

This file keeps the useful product ideas from the December 2026 UX review. It is a roadmap, not a record of every implementation detail.

## Where things are now

| Task | Where to start |
| --- | --- |
| Invite someone | **Settings → Household** |
| Link Cloudflare Access | **Settings → Account** |
| Connect a phone | **Settings → Devices → Connect a phone** |
| Test an alert | **Settings → Devices** |
| Change alert preferences | **Settings → Shipment notifications** |
| Add an order before it ships | **Add parcel → Awaiting dispatch** |
| Ask someone to receive a parcel | Open a private parcel and choose **Ask someone to receive it** |
| Save a pickup code offline | Open the parcel on Android and choose **Save for offline pickup** |
| Link two carrier numbers | Choose **Same parcel, another carrier** |
| Track a return | Open the purchase and choose **Track a return** |
| Report a missing delivery | Open the delivered parcel and choose **Can’t find this delivery?** |
| Share a delivery update | Open the parcel and choose **Share delivery update** |

## Next useful improvements

### Attach a dispatch message to a waiting order

When a shared message contains a new tracking number, offer to attach it to an order that is still awaiting dispatch. Keep the order name and close its dispatch reminder.

### Group pickups at the same place

When several visible parcels are ready at the same confirmed address, show them together with the earliest deadline first. Give directions once, but keep a separate **Show code** action for each parcel.

### Open the other boxes in a split order

Make progress such as **2 of 3 delivered** open the box list. Put the outstanding box first and let each row open its own timeline.

### Catch a return with no first scan

If a return has a recorded handover date but no carrier acceptance scan after a few business days, create one follow-up. Keep the tracking number and receipt close by. Close the follow-up as soon as a scan appears.

## Product rules worth keeping

- New members should reach a useful parcel view immediately after joining.
- One action should enable sensible first alerts and send a real test notification.
- Invitation sharing should use one link, with a separate backup code only when needed.
- Cloudflare Access and Parcelio sign-in should be explained as two separate steps.
- Shared surprise-delivery requests must not reveal the shop, item, or parcel name.
- Parcel links must be confirmed by the owner; similar dates are not enough to merge them.
- A shared delivery update must be a dated snapshot, not a public Parcelio link.
- Offline pickup data must be encrypted and cleared on expiry, collection, or sign-out.

## Deliberately deferred

Do not build **I need this before my trip**. It adds another personal deadline and alert system without enough value over the existing delivery estimate, dispatch reminder, and exception alerts.
