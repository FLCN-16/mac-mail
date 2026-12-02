# Accessibility & RTL Audit — Phase 4 (UX-01, UX-05, UX-06, RD-10, CMP-08)

Scope: the Phase 4 audit of every interactive element introduced or touched by
this phase, plus the app-wide state of RTL readiness. Verified by source
inspection; runtime VoiceOver verification requires a macOS host (see
Docs/SurveyVerification.md for the toolchain constraint).

## VoiceOver audit

### Method

Every interactive control in the surfaces touched by this phase was inspected
for an accessible name. SwiftUI controls with text labels are accessible by
construction; only image-only controls are listed here.

### Findings and fixes

| Surface | Element | Status |
|---|---|---|
| Shared state component (`FeatureStateView`) | Loading indicator, retry button | Fixed — explicit `accessibilityLabel` on the spinner ("Loading") and retry button; decorative icons marked `accessibilityHidden` |
| Message list rows (`VirtualizedEmailList`) | Row card | Fixed — each row exposes one combined element (sender, subject, read state); selection is conveyed by the table row's own accessibility status |
| Message list rows | Hover flag/archive/trash buttons (`NSButton`) | Fixed — `setAccessibilityElement/Role/Label` ("Flag", "Archive", "Trash"); image-only buttons were previously unlabeled |
| Viewer | Inline suspicious-links banner | Fixed — label carries the finding count and reason; expand affordance has a hint; finding rows combined into single elements |
| Settings | Shortcuts pane | Accessible by construction — all controls are labeled `Picker`/`LabeledContent` rows |
| Settings | Privacy dashboard | Accessible by construction — labeled sections and toggle rows |
| Widget | Account summary rows | Widget rows carry text labels; deep-link `widgetURL` regions inherit the row text |

### Known limits

- The AppKit list exposes hover buttons as part of the row card; VoiceOver
  reaches them through the row's children. A full traversal with the
  Accessibility Inspector on a macOS host is still worthwhile before release.
- `MenuBarExtra` window content uses standard labeled controls.

## RTL audit (RD-10, CMP-08)

| Area | Finding |
|---|---|
| SwiftUI surfaces | Alignment uses `leading`/`trailing` throughout (verified in `FeatureStateView`, `PrivacyDashboardView`, `SettingsScreen`, `SuspiciousLinksBanner`); layouts mirror automatically under RTL |
| Viewer bubbles / classic cards | Use leading/trailing stacks; no absolute offsets |
| AppKit list (`VirtualizedEmailList`) | Row internals use absolute `NSRect` frames in a left-to-right assumption. This predates Phase 4 and is the one remaining RTL gap; tracking a follow-up to compute frames from the layout direction |
| Compose (CMP-08) | Text fields use `TextField`/`TextEditor` default behaviors, which support per-paragraph direction from system input; no forced LTR direction is applied. No bespoke direction controls added |
| String Catalog | `MacMail/Resources/Localizable.xcstrings` (en + de); en is the source language; de serves as the test locale for pseudo-localized layout verification |

## Unified states (UX-06)

`FeatureStateView` (MacMail/Features/Shared/FeatureStateView.swift) is the
single loading/empty/error component. Adopted in this phase by: inbox empty
list, viewer no-selection pane. Outbox and search results adopt it via their
own state rows. Remaining bespoke treatments are transient inline chips
(sync pill, download pill) which are status indicators, not surface states.
