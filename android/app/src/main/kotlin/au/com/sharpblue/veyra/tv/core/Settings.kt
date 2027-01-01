package au.com.sharpblue.veyra.tv.core

import android.content.Context
import android.content.SharedPreferences
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.core.content.edit
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

data class ServerSettings(val url: String = "", val username: String = "", val password: String = "") {
    val isComplete get() = url.isNotEmpty() && username.isNotEmpty() && password.isNotEmpty()

    /** "airsonic.example.com/" becomes "https://airsonic.example.com". */
    fun tidied() = copy(url = tidyAddress(url), username = username.trim())
}

fun tidyAddress(address: String): String {
    val u = address.trim().trimEnd('/')
    return if (u.isNotEmpty() && "://" !in u) "https://$u" else u
}

/** Encrypts passwords with a key that never leaves the TV's keystore. */
interface Vault {
    fun seal(text: String): String
    fun open(sealed: String): String?
}

class KeystoreVault : Vault {
    private val key: SecretKey by lazy {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (store.getKey(NAME, null) as? SecretKey) ?: KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").run {
            init(KeyGenParameterSpec.Builder(NAME, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).build())
            generateKey()
        }
    }

    override fun seal(text: String): String {
        val cipher = Cipher.getInstance(MODE).apply { init(Cipher.ENCRYPT_MODE, key) }
        return Base64.encodeToString(cipher.iv + cipher.doFinal(text.toByteArray()), Base64.NO_WRAP)
    }

    override fun open(sealed: String): String? = runCatching {
        val bytes = Base64.decode(sealed, Base64.NO_WRAP)
        val cipher = Cipher.getInstance(MODE).apply { init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, bytes, 0, 12)) }
        String(cipher.doFinal(bytes, 12, bytes.size - 12))
    }.getOrNull()

    private companion object {
        const val NAME = "veyra"
        const val MODE = "AES/GCM/NoPadding"
    }
}

enum class Effect(val title: String) {
    surprise("Surprise Me"), kaleidoscope("Kaleidoscope"), liquid("Liquid"), tunnel("Tunnel"),
    echoes("Echoes"), prism("Prism"), acid("Acid"), squares("Sliding Squares"),
}

/** Where the slideshow's pictures come from. */
enum class PhotoPlace(val title: String) {
    Covers("Album covers"), Device("Photos on this TV"), Jellyfin("Jellyfin server"), Immich("Immich server"),
}

/** Which photos go with the song that's playing. */
enum class PhotoMatch(val title: String) {
    Off("Off"), Words("Title and lyrics"), Year("The song's year"),
}

/** The app's own settings. Compose redraws what reads them when they change. */
class Settings(context: Context, private val vault: Vault = KeystoreVault()) {
    private val prefs: SharedPreferences = context.getSharedPreferences("veyra", Context.MODE_PRIVATE)

    private fun secret(key: String) = prefs.getString(key, null)?.let(vault::open) ?: ""

    var server by mutableStateOf(ServerSettings(prefs.getString("url", "")!!, prefs.getString("username", "")!!, secret("password")))
        private set

    fun saveServer(s: ServerSettings) {
        prefs.edit { putString("url", s.url); putString("username", s.username); putString("password", vault.seal(s.password)) }
        server = s
    }

    private inner class Saved<T>(val key: String, initial: T, val put: SharedPreferences.Editor.(String, T) -> Unit) {
        var value by mutableStateOf(initial)
        operator fun getValue(owner: Any?, p: Any?) = value
        operator fun setValue(owner: Any?, p: Any?, new: T) { value = new; prefs.edit { put(key, new) } }
    }

    private fun flag(key: String, default: Boolean) = Saved(key, prefs.getBoolean(key, default)) { k, v -> putBoolean(k, v) }
    private fun number(key: String, default: Int) = Saved(key, prefs.getInt(key, default)) { k, v -> putInt(k, v) }
    private inline fun <reified E : Enum<E>> choice(key: String, default: E) =
        Saved(key, prefs.getString(key, null)?.let { runCatching { enumValueOf<E>(it) }.getOrNull() } ?: default) { k, v -> putString(k, v.name) }

    var autoSync by flag("sync.auto", true)
    var opensWithMusic by flag("show.opensWithMusic", false)
    var effect by choice("show.effect", Effect.surprise)
    /** How strong the effects are, in tenths. */
    var strength by number("show.strength", 7)
    var secondsPerPhoto by number("show.seconds", 10)
    var showsLyrics by flag("show.lyrics", true)
    var photoPlace by choice("show.place", PhotoPlace.Covers)
    var photoMatch by choice("show.match", PhotoMatch.Off)

    var immichUrl by mutableStateOf(prefs.getString("immich.url", "")!!)
        private set
    var immichKey by mutableStateOf(secret("immich.key"))
        private set
    var immichAlbum by mutableStateOf(prefs.getString("immich.album", null))
        private set

    fun saveImmich(url: String, key: String) {
        if (url != immichUrl) saveImmichAlbum(null)
        prefs.edit { putString("immich.url", url); putString("immich.key", vault.seal(key)) }
        immichUrl = url
        immichKey = key
    }

    fun saveImmichAlbum(id: String?) {
        prefs.edit { putString("immich.album", id) }
        immichAlbum = id
    }

    /** The engine's login for Jellyfin, or null when signed out. It includes
     *  the address it's for, so it can't be sent to another. */
    var jellyfin by mutableStateOf(secret("jellyfin.login").let { runCatching { Json.parseToJsonElement(it) as? JsonObject }.getOrNull() })
        private set
    var jellyfinAlbum by mutableStateOf(prefs.getString("jellyfin.album", null))
        private set
    /** The address last typed, to start from next time. */
    var jellyfinUrl by mutableStateOf(prefs.getString("jellyfin.url", "")!!)
        private set

    fun saveJellyfin(login: JsonObject?) {
        saveJellyfinAlbum(null)
        prefs.edit { if (login == null) remove("jellyfin.login") else putString("jellyfin.login", vault.seal(login.toString())) }
        jellyfin = login
    }

    fun saveJellyfinAlbum(id: String?) {
        prefs.edit { putString("jellyfin.album", id) }
        jellyfinAlbum = id
    }

    fun saveJellyfinUrl(url: String) {
        prefs.edit { putString("jellyfin.url", url) }
        jellyfinUrl = url
    }

    /** Where playback had got to. */
    var position: Double
        get() = prefs.getFloat("position", 0f).toDouble()
        set(v) = prefs.edit { putFloat("position", v.toFloat()) }

    companion object { val photoLengths = listOf(5, 10, 20, 30, 60) }
}
