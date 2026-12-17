---
trigger: always_on
description: Enforce sandbox-only command execution and avoid running Flutter/network-dependent CLI commands.
---

# Workspace Rules

- **Sandbox Only**: Do not run any commands outside the sandbox (`BypassSandbox` must always remain `false`).
- **Sandbox CLI Behavior**: `flutter` CLI commands (e.g., `flutter --version`, `flutter pub get`, `flutter test`) and network-dependent `npx` commands hang or fail inside the sandbox. Do not run them in the sandbox; instead, edit files directly and ask the user to run `flutter pub get`, `flutter analyze`, or `flutter test` locally when needed.
