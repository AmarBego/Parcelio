package io.github.amarbego.parcelio.data

import io.github.amarbego.parcelio.api.Pickup
import io.github.amarbego.parcelio.api.Shipment
import io.github.amarbego.parcelio.api.ShipmentDetail
import java.time.Instant
import java.time.ZoneId
import org.junit.Assert.*
import org.junit.Test

class OfflinePickupTest {
    private val now = Instant.parse("2026-10-24T22:30:00Z").toEpochMilli()
    private val zone = ZoneId.of("Europe/Zurich")
    private val parcel = Shipment(3, "TRACK003", stage = "ready_for_pickup", owned = true, visibility = "household")
    private val detail = ShipmentDetail(parcel, emptyList(), Pickup(point = "Locker 8", code = "00038", deadline = "2026-10-25"))

    @Test fun keepsOriginalCodeThroughTheLocalDeadlineIncludingClockChange() {
        val saved = requireNotNull(OfflinePickup.from(detail, now, zone))
        assertEquals("00038", saved.code)
        assertEquals("Locker 8", saved.point)
        assertEquals(Instant.parse("2026-10-25T23:00:00Z").toEpochMilli(), saved.expiresAt)
        assertNull(OfflinePickup.from(detail, saved.expiresAt, zone))
    }

    @Test fun collectionArchivalAndOwnershipRestrictWhichCardsCanBeSaved() {
        for (ineligible in listOf(parcel.copy(owned = false), parcel.copy(status = "delivered"), parcel.copy(archivedAt = "today"))) {
            assertNull(OfflinePickup.from(detail.copy(parcel = ineligible), now, zone))
        }
        assertNull(OfflinePickup.from(detail.copy(pickup = Pickup(code = "")), now, zone))
        val withoutDeadline = requireNotNull(OfflinePickup.from(detail.copy(pickup = Pickup(code = "007")), now, zone))
        assertEquals(now + 7 * 86_400_000L, withoutDeadline.expiresAt)
    }
}
