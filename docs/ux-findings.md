# Parcelio UX findings and product ideas

The review below records the v0.8.0 experience on 4 December 2026. Parcelio v0.9.0 includes the onboarding changes, the eight household features below, and all four earlier parcel ideas. The personal trip-deadline proposal is deferred.

| To do this | Start here |
| --- | --- |
| Invite someone or link an Access login | **Settings → Household** for the invitation, **Settings → Account** for the member’s sign-in |
| Connect a phone or test an alert | **Settings → Devices**. The first eligible parcel also offers delivery alerts. |
| Check a delivery text or track several boxes | Share the text to Android and review matches or select the boxes to save. |
| Remember an order without a tracking number | **Add parcel → Awaiting dispatch** on web, **Order follow-ups** on Android |
| Get help receiving a surprise | Open a private parcel and choose **Ask someone to receive it**. The recipient sees the sender, their request and the dates or carrier window the sender shared. |
| Keep a collection code handy | Choose **Save for offline pickup** on Android. Open **Saved pickup codes** from the overview. |
| Link the local carrier | Choose **Same parcel, another carrier** on web or **Same parcel as…** on Android. |
| Track a return through reimbursement | Open the purchase and choose **Track a return**. Share a receipt photo to Android or attach one on the return. |
| Report a missing delivery or share an update | Open the delivered parcel to report it missing. **Share delivery update** previews a dated message on web and Android. |

## Ideas after v0.9.1

- **Attach a shipping message to an order you’re waiting for.** When someone shares a dispatch text on Android or pastes it into Add parcel on the web, offer to open any number they already track. For a new number, let them choose one of their waiting orders or create a parcel. Choosing the order keeps its name, attaches the number and closes its dispatch reminder in one step.
- **Collect several parcels at one stop.** If two parcels the member can see are ready at the same confirmed pickup address, show them together with the earliest deadline first. Offer directions once. At the counter, each parcel has its own **Show code** action. Keep separate entries when the carrier only supplies a shop name.
- **Open the other boxes in a split order.** Make **2 of 3 delivered** open a short list of the boxes the member can see, with the outstanding box first. Each row opens that box’s timeline. This answers “which one is missing?” from either delivered box.
- **Catch a return that never gets its first scan.** Use the recorded drop-off date to offer one follow-up if the carrier still hasn’t acknowledged the parcel after a few business days. Bring the tracking number and any saved receipt into reach, and cancel the follow-up when an acceptance scan arrives.

## Getting from an invitation to a useful first alert

### An enabled browser can still receive zero shipment alerts

A new account starts with all seven shipment alert types off. Registering the browser under **Devices** can show “Notifications enabled” while those switches live under **Shipment notifications**. Background Web Push also asks the operator to generate keys and configure the server. [Device enrollment](../assets/js/push_device.js) · [Alert selection](../lib/parcelio/notifications.ex) · [Server setup](web-push.md)

After someone adds or follows their first parcel, offer **Notify me about deliveries and problems** and **Maybe later**. For a new account, that tap should request permission and select delivered, exception and recipient-action alerts. Respect any choices a returning member has made. Offer **Send a test to this device** through the same delivery path a real alert uses. If alerts only work with a tab open, say so on the button. Let the server generate its push keys once, preserve them through restarts and restores, and honor keys the operator already supplied.

### Joining takes two copies and two password entries

The admin copies the address and one-time code separately. The recipient pastes the code, supplies a display name and enters a password twice. An invitation addressed to an email already fills that field. [Invitation dialog](../lib/parcelio_web/live/user_live/household.html.heex) · [Join form](../lib/parcelio_web/controllers/household_access_html/account_form.html.heex)

Give the admin one **Share invitation** action, with **Copy invitation** on desktop. Put the public address and the separate one-time code on their own lines in the private message. For an addressed invitation, show the email and ask for the password once, with **Show password** and the 15-character minimum visible. Let the name wait. Take the new member to the shared parcels they can see, or offer **Track your first parcel** in the empty overview.

### Returning members can face two sign-ins

Cloudflare Access admits the browser to the site. Parcelio then authenticates the household member. The local login page also offers little help to someone who forgot their password. [Current sign-in behavior](single-sign-on.md) · [Login screen](../lib/parcelio_web/live/user_live/login.ex)

For installations that opt in, let a signed-in member link their Access identity once. On a later visit, verify the signed identity for the configured Cloudflare team and application before opening the linked, active account. Keep provider-required sign-in and fresh confirmation for sensitive actions enforceable. On the ordinary password screen, **Can’t sign in?** should explain how to get a reset code from a household admin and where a sole admin can recover access. [Cloudflare token validation](https://developers.cloudflare.com/cloudflare-one/access-controls/applications/http-apps/authorization-cookie/validating-json/) · [Administrator recovery](maintenance.md#recover-administrator-access)

## Other things a household could do with Parcelio

### Check a delivery text before acting on it

A text says a parcel is being held for a fee. Share the text to Parcelio. Android already extracts tracking numbers. If one matches a parcel visible to this member, open its latest known scan and offer the carrier’s official tracking page from an independent source. For an unknown number, say **No matching parcel**. A match identifies the shipment only. Leave the message’s links unopened. [Existing text sharing](../parcelio_app/app/src/main/java/io/github/amarbego/parcelio/ui/shipments/SharedTracking.kt) · [Swiss Post guidance on delivery messages](https://site.post.ch/en/about-us/security/phishing-and-fraud)

### Remember the order that never shipped

Today a parcel needs a tracking number. Let someone save “Headphones · shop promised to ship by Friday” straight after checkout. If the date passes and the order is still waiting, offer **Follow up with the shop**. When the dispatch email arrives, attach its number to that same entry and cancel the reminder. The household can use this with an order name and a date alone. [Current parcel fields](../lib/parcelio/tracking/parcel.ex)

### Deferred · Tell me while I still have time to make other plans

The charger is for a trip on Friday. Let its owner choose **I need this by Friday** and ask for a heads-up on Thursday afternoon. Alert them earlier if the carrier moves its estimate past Friday. If Thursday arrives with no delivery scan, show the last confirmed update so they can decide whether to buy a spare. A delivered scan cancels the reminder. This works even for someone who has muted routine tracking alerts.

### Get help receiving a surprise

Someone orders a birthday gift and needs their partner to answer the door. From a private parcel, choose **Ask someone to receive it**. The selected member sees “A parcel for Alex is due Friday” and can tap **I’ll be home** or **I’ve got it**. Share just the request and any supplied delivery window. Use that same limited wording in notifications so the shop or item name cannot spoil the gift. Today parcel visibility is either private or household-wide. [Parcel visibility](../lib/parcelio/tracking/parcel.ex)

### Take the pickup code into a locker room with no reception

Put **Save for offline pickup** next to the code on Android. Save the address, original code and last-updated time for that parcel on the owner’s phone. Someone standing at the locker should be able to reveal the code in airplane mode. Protect the saved card on-device and clear it on expiry, sign-out or the next sync confirming collection. [Existing pickup details](../lib/parcelio/tracking.ex)

### Follow one box across two carriers

An overseas shop gives one tracking number and the local carrier sends another. When adding the second, offer **Same parcel as…**. Keep one parcel with both numbers, label each scan by carrier, and make the local carrier easy to contact. Start with the owner confirming the link. Similar delivery dates alone are poor evidence that two boxes are the same one.

### Keep the evidence when handing over a return

At the counter, share a photo of the drop-off receipt and attach it to the return. Keep the date the customer handed it over distinct from the first carrier scan. If that scan never appears, the member has the tracking number and the receipt together when the shop asks for proof. Give them a choice to keep the photo on their phone. Parcelio’s Android share flow currently accepts text. [Android share entry point](../parcelio_app/app/src/main/java/io/github/amarbego/parcelio/MainActivity.kt) · [Android image sharing](https://developer.android.com/training/sharing/receive)

### Connect Android from a browser that already knows the server

Offer **Connect my phone** in the web app. On a computer, show a QR containing only the public instance address for the Android app to scan. On the same phone, offer **Open this server in Parcelio**. Show the hostname before connecting and carry it into the existing gateway and device approval flow. A household member can pair a phone without having to know how to spell the server address. [Current Android pairing steps](../parcelio_app/README.md#connect)

### Send an update someone can read outside the household

A friend asks when the box you sent will arrive. **Share delivery update** could preview a message like “Expected Friday. Last carrier update Thursday at 16:10.” Send it through the phone’s share sheet as a dated snapshot. The friend can read it in chat even when Parcelio sits behind Access. Include only the status, dates and optional name the sender selects.

## Earlier parcel ideas worth keeping

- **Pickup deadlines.** Show the carrier’s collection deadline or let the owner enter it from the notice. Remind the person who claimed pickup, or the owner if nobody claimed it. Reschedule if the deadline changes.
- **Split orders.** Let a member select several tracking numbers from one message, name the order once and see “2 of 3 delivered.” Each box keeps its own ETA and scans.
- **Marked delivered, still missing.** Bring the parcel back under **Needs attention**, copy the tracking number and last scan for support, and close it with **Found it**.
- **Returns through to refund.** Link the return shipment to the purchase. Once the carrier records delivery to the retailer, offer a reminder to check that the money arrived.
