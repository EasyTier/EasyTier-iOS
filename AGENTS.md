# AGENTS.md

Project-specific rules and conventions for EasyTier Apple (iOS / macOS).

## Profile Draft Persistence vs. Connection Validation

- **Draft editing and persistence must never throw validation errors.** `ProfileStore` and draft autosave/switching use non-throwing `NetworkProfile.normalizeForDraft()` so half-typed or invalid fields never pop error alerts or block profile switching.
- **Single source of truth for connection readiness:** `NetworkProfile.connectionValidationIssues`, `canConnect`, and `validateForConnection()` share the same rules (peer public keys, DERP rules, secure mode keys, enabled VPN Portal keys & clients). Do not validate hidden/disabled fields (e.g. skip VPN Portal private key validation when `enableVPNPortal == false`).
- **Centralized `VPNConfig` publishing:** When a local profile cannot connect (or Web mode `server` is empty), save the draft normally and clear `VPNConfig` (`clearConnectionOptions()`). Never publish stale `VPNConfig` after an async `session.save()` if `currentProfile` mutated while suspended, and clear stale `VPNConfig` during startup sync if the loaded profile is invalid.
- **Guard all secondary connection entry points:** `MenuBarView`, `Widget`, and `ControlWidget` must check `hasReadyConnectionOptions()` (or reactive `VPNConfig` readiness) before starting the tunnel.

## UI & UX Conventions (iOS / macOS)

- **Prefer clear error feedback over unexplained disabled buttons:** In the main editor (`DashboardView`, `NetworkEditView`), do not disable the Connect button or mode-switch buttons (e.g. `use_credential`) due to profile validation errors. Keep them clickable so inline red hints and `validateForConnection()` alerts explain the exact issue.
- **Keep single-input flows lightweight:** Use native SwiftUI `.alert` with `TextField` (with iOS 26 / macOS 26 `role: .confirm` support) rather than full-screen sheets for single-field inputs (e.g. DERP Map import).
- **Keep secondary actions visually secondary:** Place auxiliary actions (e.g. "Import from DERP Map…") inside the Section `footer` below help text rather than alongside primary list-add rows.
- **Stay provider-neutral:** Do not hardcode or promote third-party hosted relay URLs (e.g. `tailcat.dev`) in the UI; accept user-supplied `http://` / `https://` URLs or JSON.
