---
description: Stateful storage, editor-service lifetimes, and native map-view retention.
applyTo: "frontend/appflowy_flutter/lib/startup/**,frontend/appflowy_flutter/lib/shared/**,frontend/appflowy_flutter/lib/workspace/application/settings/**,frontend/appflowy_flutter/lib/plugins/document/presentation/editor_plugins/actions/**,frontend/appflowy_flutter/packages/appflowy_editor/lib/src/editor/editor_component/service/**,frontend/appflowy_flutter/lib/extensions/**"
---

## Stateful storage dependencies

Keep `ApplicationDataStorage` registered with `registerLazySingleton`, not `registerFactory`: startup warms `cachedPath`, which synchronous cross-device image/file resolution needs. Cache the final validated path only after any invalid-path fallback. When debugging synced media, verify the receiving file and test rendering through the real dependency registration; a fake storage object with an overridden cached path can hide a production lifetime bug.

## Editor-service lifetimes

Read-only mobile editors and previews disable the selection service, so keep the action gutter but do not mount buttons that register selection interceptors until the editor is editable. Cover disabled-to-enabled transitions with a real editor, not only a mocked `EditorService`. Host widget tests cannot override `universal_platform`; mount the real `MobileSelectionServiceWidget` and its `EditorScrollController` provider directly to test mobile drag targets, and verify platform-specific cursor UI on Android.

## Native map retention

Android's `InAppWebViewKeepAlive` restores the existing native view without another initial load or `onLoadStop`, so a restored drawn map must start with its loading overlay hidden. Do not retain failed or unfinished pages; keep reuse scoped to the same URL and language through the bounded `GoogleMapsIdlePages` helper, while explicit Refresh still reloads. Test the real Android Dart adapter's creation parameters and verify the native WebView object is unchanged on device, not only that a cached controller exists.
