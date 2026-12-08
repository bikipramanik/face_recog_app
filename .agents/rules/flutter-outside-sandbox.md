---
trigger: always_on
description: Run Flutter and Dart CLI commands outside the Windows sandbox so they do not hang.
---

# Flutter & Dart CLI Execution Rule

On this Windows workspace, `flutter` and `dart` CLI commands (such as `flutter pub get`, `flutter analyze`, `dart analyze`, `flutter test`, and `flutter run`) hang inside the default sandbox.

Always execute `flutter` and `dart` CLI commands with `BypassSandbox: true`.
