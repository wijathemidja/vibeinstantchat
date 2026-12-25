package com.wijathemidja.vibeinstantchat

import android.app.Activity
import android.content.ComponentName
import android.content.pm.PackageManager
import android.util.Base64
import com.android.billingclient.api.AcknowledgePurchaseParams
import com.android.billingclient.api.BillingClient
import com.android.billingclient.api.BillingClient.BillingResponseCode
import com.android.billingclient.api.BillingClient.ProductType
import com.android.billingclient.api.BillingClientStateListener
import com.android.billingclient.api.BillingFlowParams
import com.android.billingclient.api.BillingResult
import com.android.billingclient.api.PendingPurchasesParams
import com.android.billingclient.api.ProductDetails
import com.android.billingclient.api.Purchase
import com.android.billingclient.api.QueryProductDetailsParams
import com.android.billingclient.api.QueryPurchasesParams
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.security.KeyFactory
import java.security.Signature
import java.security.spec.X509EncodedKeySpec

/**
 * Purchases through Google Play alone. Google signs every purchase and vibeinstantchat
 * checks that signature here, so it needs no purchase server and learns
 * nothing about the buyer.
 */
class StoreBridge(messenger: BinaryMessenger, private val activity: Activity) {
    private val channel = MethodChannel(messenger, "vibeinstantchat/store")
    private val details = mutableMapOf<String, ProductDetails>()
    private var buying: MethodChannel.Result? = null

    private val client = BillingClient.newBuilder(activity)
        .enablePendingPurchases(PendingPurchasesParams.newBuilder().enableOneTimeProducts().build())
        .setListener { outcome, purchases -> activity.runOnUiThread { bought(outcome, purchases) } }
        .build()

    init {
        channel.setMethodCallHandler { call, result ->
            connected(result) {
                @Suppress("UNCHECKED_CAST")
                when (call.method) {
                    "products" -> products(call.arguments as List<String>, result)
                    "owned", "restore" -> owned(result)
                    "buy" -> buy(call.arguments as String, result)
                    else -> result.notImplemented()
                }
            }
        }
    }

    fun close() = client.endConnection()

    private fun MethodChannel.Result.failed() = error("store", null, null)

    private fun connected(result: MethodChannel.Result, then: () -> Unit) {
        if (client.isReady) return then()
        client.startConnection(object : BillingClientStateListener {
            private var told = false
            override fun onBillingSetupFinished(outcome: BillingResult) = activity.runOnUiThread {
                if (told) return@runOnUiThread
                told = true
                if (outcome.responseCode == BillingResponseCode.OK) then() else result.failed()
            }

            override fun onBillingServiceDisconnected() {}
        })
    }

    private fun products(ids: List<String>, result: MethodChannel.Result) {
        val wanted = ids.map {
            QueryProductDetailsParams.Product.newBuilder().setProductId(it).setProductType(ProductType.INAPP).build()
        }
        client.queryProductDetailsAsync(
            QueryProductDetailsParams.newBuilder().setProductList(wanted).build(),
        ) { outcome, found ->
            activity.runOnUiThread {
                if (outcome.responseCode != BillingResponseCode.OK) return@runOnUiThread result.failed()
                found.productDetailsList.forEach { details[it.productId] = it }
                result.success(
                    details.mapValues { it.value.oneTimePurchaseOfferDetails?.formattedPrice.orEmpty() },
                )
            }
        }
    }

    private fun owned(result: MethodChannel.Result) {
        client.queryPurchasesAsync(
            QueryPurchasesParams.newBuilder().setProductType(ProductType.INAPP).build(),
        ) { outcome, purchases ->
            activity.runOnUiThread {
                if (outcome.responseCode != BillingResponseCode.OK) return@runOnUiThread result.failed()
                val good = purchases.filter(::genuine)
                good.forEach(::acknowledge)
                result.success(good.flatMap { it.products })
            }
        }
    }

    private fun buy(id: String, result: MethodChannel.Result) {
        val product = details[id] ?: return result.failed()
        if (buying != null) return result.failed()
        buying = result
        val params = BillingFlowParams.newBuilder().setProductDetailsParamsList(
            listOf(BillingFlowParams.ProductDetailsParams.newBuilder().setProductDetails(product).build()),
        ).build()
        if (client.launchBillingFlow(activity, params).responseCode != BillingResponseCode.OK) {
            buying = null
            result.failed()
        }
    }

    private fun bought(outcome: BillingResult, purchases: List<Purchase>?) {
        val result = buying
        buying = null
        when (outcome.responseCode) {
            BillingResponseCode.USER_CANCELED -> result?.success("cancelled")
            BillingResponseCode.OK -> {
                val good = purchases.orEmpty().filter(::genuine)
                good.forEach(::acknowledge)
                when {
                    good.isNotEmpty() -> result?.success("bought")
                    purchases.orEmpty().any { it.purchaseState == Purchase.PurchaseState.PENDING } ->
                        result?.success("pending")
                    else -> result?.failed()
                }
                channel.invokeMethod("changed", null)
            }
            else -> result?.failed()
        }
    }

    /** Google cancels purchases that are not acknowledged within three days. */
    private fun acknowledge(p: Purchase) {
        if (p.isAcknowledged) return
        client.acknowledgePurchase(
            AcknowledgePurchaseParams.newBuilder().setPurchaseToken(p.purchaseToken).build(),
        ) {}
    }

    /** Without the app's public key from Google Play, nothing counts as bought. */
    private fun genuine(p: Purchase): Boolean = p.purchaseState == Purchase.PurchaseState.PURCHASED && try {
        val key = KeyFactory.getInstance("RSA")
            .generatePublic(X509EncodedKeySpec(Base64.decode(BuildConfig.PLAY_PUBLIC_KEY, Base64.DEFAULT)))
        Signature.getInstance("SHA1withRSA").run {
            initVerify(key)
            update(p.originalJson.toByteArray())
            verify(Base64.decode(p.signature, Base64.DEFAULT))
        }
    } catch (_: Exception) {
        false
    }
}

/** Changes the icon on the home screen. Each one is an alias in the manifest. */
class IconBridge(messenger: BinaryMessenger, private val activity: Activity) {
    private val names = listOf("Night", "Day", "Neon", "Ember", "Forest", "Violet", "Mono")
    private fun part(name: String) = ComponentName(activity, "com.wijathemidja.vibeinstantchat.Icon$name")

    init {
        MethodChannel(messenger, "vibeinstantchat/icon").setMethodCallHandler { call, result ->
            val packages = activity.packageManager
            when (call.method) {
                "get" -> result.success(
                    names.drop(1).firstOrNull {
                        packages.getComponentEnabledSetting(part(it)) == PackageManager.COMPONENT_ENABLED_STATE_ENABLED
                    }?.let { "Icon$it" },
                )
                "set" -> {
                    val chosen = (call.arguments as String?)?.removePrefix("Icon") ?: "Night"
                    if (chosen !in names) return@setMethodCallHandler result.error("icon", null, null)
                    // The new one first, so the app is never without an icon.
                    for (name in listOf(chosen) + (names - chosen)) {
                        packages.setComponentEnabledSetting(
                            part(name),
                            if (name == chosen) PackageManager.COMPONENT_ENABLED_STATE_ENABLED
                            else PackageManager.COMPONENT_ENABLED_STATE_DISABLED,
                            PackageManager.DONT_KILL_APP,
                        )
                    }
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }
}
