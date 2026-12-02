package io.github.amarbego.parcelio.api

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

internal const val COMPATIBILITY_PATH = "/api/compatibility"
internal const val MOBILE_API_VERSION = 1

internal enum class CompatibilityStatus(val blocking: Boolean = false) {
    Compatible,
    UpdateRecommended,
    UpdateAndroid(true),
    UpdateServer(true),
    NoSharedApi(true),
}

@Serializable
internal data class ServerCompatibility(
    @SerialName("server_version") val serverVersion: String,
    @SerialName("api_versions") val apiVersions: Set<Int>,
    val features: Map<String, Int> = emptyMap(),
    @SerialName("minimum_android_build") val minimumAndroidBuild: Int? = null,
    @SerialName("recommended_android_build") val recommendedAndroidBuild: Int? = null,
) {
    fun valid() = serverVersion.isNotBlank() && serverVersion.length <= 64 &&
        apiVersions.isNotEmpty() && apiVersions.all { it > 0 } &&
        (minimumAndroidBuild == null || minimumAndroidBuild > 0) &&
        (recommendedAndroidBuild == null || recommendedAndroidBuild > 0)

    fun status(androidBuild: Int, apiVersion: Int = MOBILE_API_VERSION): CompatibilityStatus = when {
        apiVersions.all { it > apiVersion } -> CompatibilityStatus.UpdateAndroid
        apiVersions.all { it < apiVersion } -> CompatibilityStatus.UpdateServer
        apiVersion !in apiVersions -> CompatibilityStatus.NoSharedApi
        minimumAndroidBuild != null && androidBuild < minimumAndroidBuild -> CompatibilityStatus.UpdateAndroid
        recommendedAndroidBuild != null && androidBuild < recommendedAndroidBuild -> CompatibilityStatus.UpdateRecommended
        else -> CompatibilityStatus.Compatible
    }

    fun supports(feature: String, version: Int = 1) = (features[feature] ?: 0) >= version
}
