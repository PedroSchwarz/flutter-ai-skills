# Impeller in Flutter 3.41

## Backends per platform

| Platform | Renderer in 3.41 | Opt out? |
|---|---|---|
| iOS | Impeller on Metal, only | No. Skia is gone on iOS |
| Android API 29+ with Vulkan 1.1 + required extensions, GPU not deny-listed | Impeller on **Vulkan** | `--no-enable-impeller` / manifest flag (Skia OpenGL ES) |
| Android API 29+ failing any Vulkan check | Impeller on **OpenGL ES** | same |
| Android 9 (API 28) and older | Impeller on **OpenGL ES** (always) | same |
| macOS | Opt-in in 3.41 (docs say it becomes the default in a later release) | `FLTEnableImpeller` in Info.plist |
| Web | Skia (CanvasKit/Skwasm) | n/a |

Vulkan deny-lists change per release. Since 3.29, Vulkan is disabled on MediaTek/PowerVR SoCs that produced black screens and crashes. 3.41 adds "fall back to OpenGL ES on older Adreno GPUs" (#177747) and deny-lists Adreno 640 and 650 for Vulkan (#178833). Common non-Vulkan cases: 64-bit kernels with 32-bit userspace (`armv7l`), and RAM-constrained Android Go devices.

The `flutter run --help` text for `--enable-impeller` still says Impeller isn't the Android default. That help text is outdated; the docs and engine behavior above apply.

## Which backend is running?

- **Logcat** prints a line starting with `Using the Impeller rendering backend` and naming the backend. When Vulkan fails and Impeller falls back, more than one line can appear. Check this first on any "jank only on device X" report:

  ```bash
  adb logcat | grep -i "impeller"
  ```

- **In Dart**, `ui.ImageFilter.isShaderFilterSupported` returns true exactly when Impeller is enabled (any backend). It can't tell Vulkan from OpenGL ES.

```dart
/// True when the engine renders with Impeller (Vulkan, OpenGL ES or Metal).
/// It doesn't tell you which backend; logcat does.
bool get isImpeller => ui.ImageFilter.isShaderFilterSupported;
```

Record the backend (from QA notes or a native channel) next to frame metrics. OpenGL ES devices are usually your low tier anyway (see `device-tiers.md`).

## What "shader compilation jank" means now

Under Skia, shaders were generated and compiled while frames were drawing. The workaround was SkSL capture (`--cache-sksl`, `--bundle-sksl-path`), which no longer exists in 3.41. Impeller compiles its shaders offline and prepares its pipelines before the Dart isolate starts, so first-run animations aren't janky because of shader compilation.

What can still produce a single long raster frame the first time:

| First-use cost | Where you see it | Mitigation |
|---|---|---|
| Uploading a newly decoded image to the GPU | First frame of a screen with big images, hero flights | `cacheWidth`, `precacheImage` before navigating |
| Offscreen targets for `saveLayer`, blur, `ShaderMask`, `ColorFiltered` | First frame an effect appears | Avoid the effect on low tier; show it after the route transition settles |
| Glyph atlas growth (new font, size, weight, script, emoji) | First CJK/emoji/large-title screen | Fewer distinct sizes/weights; don't animate font size |
| Loading a custom `FragmentProgram` | First use of a custom shader | `FragmentProgram.fromAsset` at startup or before the screen |

```dart
/// Precache the next screen's hero image so its decode + upload happen
/// during the current screen, not on the transition's first frame.
Future<void> openDetail(BuildContext context, ImageProvider hero, Route<void> route) async {
  await precacheImage(hero, context);
  if (!context.mounted) return;
  await Navigator.of(context).push(route);
}
```

DevTools still marks "shader compilation" frames in dark red, but only for Skia. Under Impeller, read a long first frame as one of the costs above.

## Expensive operations and cheaper replacements

| Costly | Why | Cheaper |
|---|---|---|
| `BackdropFilter` + `ImageFilter.blur` | Copies everything behind it to an offscreen texture, then blurs | Translucent solid surface (`surfaceContainerHighest` at high alpha). Use `ImageFiltered` if blurring the widget itself |
| N `BackdropFilter`s on screen (list rows, chips) | N backdrop reads | `BackdropGroup` + `BackdropFilter.grouped` (one read; filters must not overlap) |
| Large blur sigma over full screen | Cost scales with area and sigma | Clip the blur tightly (`ClipRect`/`ClipRRect`), lower sigma on low tier |
| `Opacity` over a subtree | `saveLayer` | `FadeTransition`/`AnimatedOpacity`, or put alpha in the color |
| `ShaderMask`, `ColorFiltered` over large/animated content | `saveLayer` | Pre-render a masked asset, or apply the effect to a static image only |
| `Clip.antiAliasWithSaveLayer` | `saveLayer` per clip | `Clip.antiAlias` or `Clip.hardEdge`; rounded corners via `BoxDecoration.borderRadius` |
| Many overlapping `ClipPath`s | Clip work per layer | Shape the content (decorations, `ShapeBorder`) instead of clipping |
| Big `BoxShadow` blur radii on many items | Blurred mask per shadow | Material elevation/tonal surfaces; smaller blur; no shadows on low tier |
| Animated full-screen gradient | Full-screen fill every frame | Static gradient behind a `RepaintBoundary`, animate a small overlay |

### Bounded blur (3.41)

`BackdropFilter` takes either `filter:` (a `ui.ImageFilter`) or `filterConfig:` (an `ImageFilterConfig`). `ImageFilterConfig.blur(bounded: true)` samples only inside the widget's bounds. That's the iOS-style frosted glass with no color bleeding at the edges. It costs about the same as a regular blur, so it doesn't make blur cheap.

```dart
class FrostedPanel extends StatelessWidget {
  const FrostedPanel({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: BackdropFilter(
          filterConfig: const ImageFilterConfig.blur(sigmaX: 20, sigmaY: 20, bounded: true),
          child: ColoredBox(
            color: ColorScheme.of(context).surface.withValues(alpha: 0.5),
            child: child,
          ),
        ),
      );
}
```

## Diagnosing with Impeller off (Android only)

1. `flutter run --profile --no-enable-impeller`, same device, same gesture, then compare traces.
2. Impeller **slower** than Skia on one effect: minimize to a single-file repro.
3. Impeller **renders wrong** (black screen, artifacts, missing blur): record the backend from logcat, then try another device with the other backend. Vulkan-only bugs are common deny-list candidates.
4. Ship-time opt-out (last resort), inside `<application>` in `AndroidManifest.xml`:

   ```xml
   <meta-data
       android:name="io.flutter.embedding.android.EnableImpeller"
       android:value="false" />
   ```

   This switches *all* Android users to Skia. Docs say the opt-out will be removed in a future release, so pair it with a filed issue and a plan to remove it.

## Filing an Impeller bug

Title prefixed `[Impeller]`, at https://github.com/flutter/flutter/issues/new/choose, with:

- `flutter doctor -v` and the exact Flutter version (3.41.x),
- device model, SoC/GPU (e.g. "Adreno 610", "Mali-G52"), Android version, backend line from logcat,
- a minimal `main.dart` repro (no plugins if possible),
- screenshots/screen recording for rendering bugs,
- a DevTools Performance export, zipped, for performance bugs,
- whether `--no-enable-impeller` changes it.

## Other flags worth knowing (verified against `flutter run --help -v` on 3.41.9)

| Flag | Use |
|---|---|
| `--profile` | Always, for measuring |
| `--[no-]enable-impeller` | Android/desktop: toggle Impeller for diagnosis |
| `--enable-vulkan-validation` | Vulkan validation layers when testing engine-level rendering bugs (slow; not for timing) |
| `--trace-to-file=<path.binpb>` | Perfetto-format trace of the run |
| `--trace-systrace` | Send trace events to the system tracer (Android/iOS/macOS) |
| `--endless-trace-buffer` | Keep all events instead of a ring buffer (long sessions) |
| `--trace-startup` | Startup trace then exit |
| `--trace-skia` | Skia-only tracing; meaningless under Impeller |
| `--purge-persistent-cache` | Not available on stable; Skia-era shader cache tool |
| `--cache-sksl` / `--bundle-sksl-path` | Removed; don't use |
