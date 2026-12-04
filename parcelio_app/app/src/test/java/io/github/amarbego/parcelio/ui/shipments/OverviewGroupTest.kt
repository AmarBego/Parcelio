package io.github.amarbego.parcelio.ui.shipments

import io.github.amarbego.parcelio.api.Shipment
import org.junit.Assert.assertEquals
import org.junit.Test

class OverviewGroupTest {
    private val shipment = Shipment(1, "AB1234", visibility = "private", owned = true)

    @Test fun serverGroupingAccountsForRecipientActionsAndDeliveryWindows() {
        assertEquals(OverviewGroup.Action, shipment.copy(stage = "customs", overviewGroup = "action").group)
        assertEquals(OverviewGroup.Today, shipment.copy(deliveryLabel = "Monday – Friday", overviewGroup = "today").group)
        assertEquals(OverviewGroup.Attention, shipment.copy(deliveryLabel = "Tomorrow", overviewGroup = "attention").group)
    }

    @Test fun olderServersKeepPickupSeparateFromDelays() {
        assertEquals(OverviewGroup.Pickup, shipment.copy(stage = "ready_for_pickup", deliveryLabel = "Today").group)
        assertEquals(OverviewGroup.Attention, shipment.copy(stage = "exception", deliveryLabel = "Today").group)
        assertEquals(OverviewGroup.Today, shipment.copy(deliveryLabel = "Today – Tomorrow").group)
        assertEquals(OverviewGroup.Waiting, shipment.group)
    }
}
