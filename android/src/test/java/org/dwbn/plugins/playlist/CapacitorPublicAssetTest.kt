package org.dwbn.plugins.playlist

import org.dwbn.plugins.playlist.data.AudioTrack
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [24])
class CapacitorPublicAssetTest {

    @Test
    fun relativeAssetPath_rewritesToPublicAssetUri() {
        assertEquals(
            "asset:///public/assets/sounds/a.mp3",
            CapacitorPublicAsset.resolve("assets/sounds/a.mp3")
        )
        assertEquals(
            "asset:///public/assets/sounds/a.mp3",
            CapacitorPublicAsset.resolve("/assets/sounds/a.mp3")
        )
        assertEquals(
            "asset:///public/assets/sounds/a.mp3",
            CapacitorPublicAsset.resolve("./assets/sounds/a.mp3")
        )
    }

    @Test
    fun schemedUrls_areUnchanged() {
        assertEquals("https://example.com/a.mp3", CapacitorPublicAsset.resolve("https://example.com/a.mp3"))
        assertEquals("file:///data/local/a.mp3", CapacitorPublicAsset.resolve("file:///data/local/a.mp3"))
        assertEquals("content://media/external/a", CapacitorPublicAsset.resolve("content://media/external/a"))
        assertEquals(
            "asset:///public/already.mp3",
            CapacitorPublicAsset.resolve("asset:///public/already.mp3")
        )
        assertEquals(
            "https://localhost/queued",
            CapacitorPublicAsset.resolve("https://localhost/queued")
        )
        assertEquals(
            "https://localhost/assets/sounds/a.mp3",
            CapacitorPublicAsset.resolve("https://localhost/assets/sounds/a.mp3")
        )
    }

    @Test
    fun parentSegment_isRejected() {
        assertEquals("assets/../sounds/a.mp3", CapacitorPublicAsset.resolve("assets/../sounds/a.mp3"))
        assertNull(CapacitorPublicAsset.bundledRelativePath("assets/../sounds/a.mp3"))
    }

    @Test
    fun nullAndBlank_passThrough() {
        assertNull(CapacitorPublicAsset.resolve(null))
        assertEquals("", CapacitorPublicAsset.resolve(""))
        assertEquals("", CapacitorPublicAsset.resolve("   "))
    }

    @Test
    fun fromUrl_usesPublicAssetUriForRelativePath() {
        val item = AudioMediaItemFactory.fromUrl("assets/sounds/a.mp3", null)
        assertEquals(
            "asset:///public/assets/sounds/a.mp3",
            item.localConfiguration?.uri.toString()
        )
    }

    @Test
    fun fromAudioTrack_rewritesRelativeAlbumArt() {
        val json = JSONObject()
        json.put("assetUrl", "assets/sounds/a.mp3")
        json.put("albumArt", "assets/covers/art.jpg")
        json.put("title", "Local")
        val item = AudioMediaItemFactory.fromAudioTrack(AudioTrack(json))
        assertEquals(
            "asset:///public/assets/sounds/a.mp3",
            item.localConfiguration?.uri.toString()
        )
        assertEquals(
            "asset:///public/assets/covers/art.jpg",
            item.mediaMetadata.artworkUri.toString()
        )
    }
}
