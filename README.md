# Aura Glass

![Aura Glass](distribution/aura-glass/icon.png)

**Version 0.1.1~beta2** · RAtnik00

Customizable glass materials for SpringBoard and Spotlight on rootless iOS 15–18, with experimental compatibility outside iOS 16. Aura Glass styles the Dock, folders, notifications, Control Center, the volume HUD, Lock Screen controls, and Search.

Open **Settings → Aura Glass** to blend the system material with glass, adjust the tint, choose one of three presets, or customize individual sections. Press and hold a live preview to compare it with the original material.

## Compatibility

The previous working build was tested on **iPhone X (iPhone10,6, arm64), iOS 16.7.5**. The renamed package passed build and migration tests. It includes arm64 and arm64e slices. Device testing for arm64e and iOS 15, 17, and 18 is pending. The renderer uses version-specific QuartzCore paths and skips activation if its required symbols cannot be resolved. System surfaces can differ between iOS versions.

Requires a rootless jailbreak, Substrate-compatible tweak injection, and PreferenceLoader. The keyboard keeps its system appearance.

The package ID is `io.github.ratnik00.auraglass`. The installer replaces the previous package and imports its preferences when the new settings files are absent. After updating the renderer, use a jailbreak-preserving userspace reboot to reload backboardd.

## Build and test

On macOS with Theos and the iOS 16.5 SDK:

```sh
make test
./tests/run.sh --sanitize
make clean
make FINALPACKAGE=1 package
python3 tests/package_manifest_test.py packages/io.github.ratnik00.auraglass_0.1.1~beta2_iphoneos-arm64.deb --release
```

The tests cover material settings, shade geometry, reset handling, renderer status, refraction, ARM64 decoding, and preference migration. The package check verifies the payload, process filters, architecture slices, and license.

## Distribution

Add the [RAtnik00 tweak repository](https://ratnik00.github.io/repo/) to Sileo or Zebra. The package icon and depictions are in [distribution/aura-glass](distribution/aura-glass).

## License

[GPL-3.0-only](LICENSE).
