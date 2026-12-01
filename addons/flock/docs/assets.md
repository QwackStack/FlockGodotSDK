# Assets

The game's uploaded files: metadata, downloads, textures, audio, and the binary cache.

← [Back to the README](../README.md)

The game's uploaded files — read the library, then fetch bytes in the shape you want them.

```gdscript
var listing: FlockResult = await Flock.assets.get_all().completed
for asset in listing.value:
    print(asset.name, " ", asset.size_bytes)

var icon: FlockResult = await Flock.assets.get_texture(asset_id).completed
if icon.ok:
    $Sprite2D.texture = icon.value

var sfx: FlockResult = await Flock.assets.get_audio_stream(asset_id).completed
if sfx.ok:
    $AudioStreamPlayer.stream = sfx.value

var raw: FlockResult = await Flock.assets.get_bytes(asset_id).completed
var path: FlockResult = await Flock.assets.get_file_path(asset_id).completed
```

```csharp
var icon = await FlockClient.Assets.GetTextureAsync(assetId);
if (icon.Ok)
    GetNode<Sprite2D>("Sprite2D").Texture = icon.Value;

var sfx = await FlockClient.Assets.GetAudioStreamAsync(assetId);
var raw = await FlockClient.Assets.GetBytesAsync(assetId);   // byte[]
```

Neither read needs a signed-in player, so a title screen can fetch its own artwork before anyone
signs in.

**Formats.** Images decode from `jpg`, `jpeg`, `png`, `webp`, `bmp`, `tga`, `svg`, `ktx` and `dds`;
audio from `mp3`, `ogg`, `oga` and `wav`. The format is worked out from the file's own leading bytes first,
because the server's `extension_type` is optional — so everything except `tga`, `dds`, `ktx` and
`svg` decodes with no help. Those four need the server to have reported an extension.
`FlockAssetProvider.IMAGE_EXTENSIONS` and `AUDIO_EXTENSIONS` are readable if you want to check first.

Asking for the wrong kind fails with `flock.asset_decode_failed` rather than handing back a blank
texture, and a corrupt file fails rather than decoding to an empty one.

A download this device cannot write (the disk is full, or the folder in `Flock.assets.cache_directory()`
cannot be written) fails with `flock.asset_not_saved`. The storage did answer, so this is not the offline
case, and it is not retried.

**Downloads stream to disk** and are cached with a size budget — `asset_cache_max_size_mb`, 100 MB by
default, least-recently-used evicted at the cap. A file downloaded once **opens again offline**,
because the cache is consulted before the network. One never downloaded on that device still fails,
which is the honest answer.

Cache entries are keyed by asset id **and** its last-updated time, so replacing a file in the
dashboard makes the old bytes unreachable rather than stale — there is no invalidation step to
remember. Download links are short-lived; when one expires mid-transfer the SDK re-reads the record
for a fresh link and retries once, so you never handle it.

```gdscript
Flock.assets.clear_cache()          # metadata and bytes
Flock.assets.clear_cache(true)      # metadata only — keeps the expensive half

print(Flock.assets.cached_count(), " files, ", Flock.assets.cached_bytes(), " bytes")
```
