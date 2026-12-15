package dev.stade.licenses

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import org.jetbrains.compose.resources.ExperimentalResourceApi
import stade.composeapp.generated.resources.Res

@Serializable
data class OpenSourceComponent(
    val name: String,
    val coordinate: String,
    val license: String,
    val texts: List<String>,
    val attribution: String? = null,
    val source: String? = null,
    @SerialName("distributed_in") val distributedIn: List<String> = emptyList()
)

@Serializable
data class OpenSourceInventory(
    val schema: Int,
    val product: String,
    val components: Int,
    val entries: List<OpenSourceComponent>
)

object OpenSourceLicenses {
    const val PRODUCT = "stade"
    private const val BUNDLE_ROOT = "files/licenses"
    private val textDigest = Regex("[0-9a-f]{64}")
    private val json = Json { ignoreUnknownKeys = true }

    fun parseInventory(bytes: ByteArray): OpenSourceInventory {
        val inventory = json.decodeFromString(OpenSourceInventory.serializer(), bytes.decodeToString())
        require(inventory.schema == 1 && inventory.product == PRODUCT)
        require(inventory.entries.isNotEmpty() && inventory.entries.size == inventory.components)
        require(inventory.entries.all { entry -> entry.texts.isNotEmpty() && entry.texts.all(textDigest::matches) })
        return inventory
    }

    fun textPath(digest: String): String {
        require(textDigest.matches(digest))
        return "$BUNDLE_ROOT/texts/$digest.txt"
    }

    @OptIn(ExperimentalResourceApi::class)
    suspend fun loadInventory(): OpenSourceInventory = parseInventory(Res.readBytes("$BUNDLE_ROOT/index.json"))

    @OptIn(ExperimentalResourceApi::class)
    suspend fun loadText(digest: String): String = Res.readBytes(textPath(digest)).decodeToString()
}
