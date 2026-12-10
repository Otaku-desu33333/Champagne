# Champagne UI

## Direction

Champagne is a macOS game shelf: the visual center is the game, while Wine and
its prefixes stay behind the scenes. Use the native system typeface and native
controls, with a midnight canvas, restrained steel-blue focus, and glass only
for navigation and small floating actions.

## Tokens

| Token | Value | Use |
| --- | --- | --- |
| Accent | `#4F78AC` | Brand tint, selected navigation, keyboard focus |
| Canvas | `#06090E` | Main window background |
| Card surface | `#0E131C` | Catalog content with text and install controls |
| Separator | white at 9% | Quiet card outlines |

## Components and behavior

- Keep Discover and Library inside the standard macOS split view and toolbar.
- Use Liquid Glass sparingly on selected navigation and compact status/actions;
  use an ultra-thin material fallback on macOS 15.
- Keep game cards opaque and artwork-led so game names, status, and install
  actions stay legible. Put compatibility notes behind a consistent info button.
- Use Steam's store header art for Steam entries, with a title-aware symbol
  fallback when art is missing or a game is publisher-only.
- Use short ease-out motion for hover and focus. Do not make hover the only way
  to reveal an action; preserve keyboard activation and visible focus.
- Respect the system's reduced-transparency and reduced-motion behavior by
  relying on native materials and SwiftUI controls instead of custom blur or
  continuous animation.

## Review checklist

- Discover and Library still expose their existing navigation and actions.
- Selected navigation, focus, and install controls are legible in dark mode.
- Glass is limited to navigation and compact controls; catalog cards stay
  readable over their dark surfaces.
