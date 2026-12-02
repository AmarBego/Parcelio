package io.github.amarbego.parcelio.notifications

import android.Manifest
import android.annotation.SuppressLint
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import io.github.amarbego.parcelio.MainActivity
import io.github.amarbego.parcelio.R

internal const val OPEN_SHIPMENT = "io.github.amarbego.parcelio.OPEN_SHIPMENT"
internal const val SHIPMENT_ID = "shipment_id"
internal const val PUSH_INSTANCE = "push_instance"
private const val CHANNEL = "shipment_updates"

internal fun Context.canPostShipmentNotifications(): Boolean {
    if (Build.VERSION.SDK_INT >= 33 &&
        checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
    ) return false

    val notifications = getSystemService(NotificationManager::class.java)
    return notifications.areNotificationsEnabled() &&
        notifications.getNotificationChannel(CHANNEL)?.importance != NotificationManager.IMPORTANCE_NONE
}

@SuppressLint("MissingPermission")
internal fun Context.showShipmentNotification(alert: PushAlert, instance: String): Boolean {
    if (!canPostShipmentNotifications()) return false
    val notifications = getSystemService(NotificationManager::class.java)
    notifications.createNotificationChannel(
        NotificationChannel(CHANNEL, "Shipment updates", NotificationManager.IMPORTANCE_DEFAULT),
    )
    val intent = Intent(this, MainActivity::class.java)
        .setAction(OPEN_SHIPMENT)
        .putExtra(SHIPMENT_ID, alert.shipment)
        .putExtra(PUSH_INSTANCE, instance)
    val open = PendingIntent.getActivity(
        this, alert.tag.hashCode(), intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
    )
    val notification = Notification.Builder(this, CHANNEL)
        .setSmallIcon(R.drawable.ic_notification)
        .setContentTitle(alert.displayTitle)
        .setContentText(alert.body)
        .setStyle(Notification.BigTextStyle().bigText(alert.body))
        .setVisibility(Notification.VISIBILITY_PRIVATE)
        .setOnlyAlertOnce(true)
        .setAutoCancel(true)
        .setContentIntent(open)
        .build()
    return try {
        notifications.notify(alert.tag, 1, notification)
        true
    } catch (_: SecurityException) {
        // Android can revoke notification permission after the check above.
        false
    }
}
