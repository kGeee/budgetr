# Archive

Code kept for reference. Nothing here is built, tested or released.

## `expo-companion/`

The Expo / React Native iPhone companion, archived on 2026-12-12 when the
native SwiftUI app in `apple/` took over as the only phone app. It lived at
`mobile/` and still expects to: `metro.config.js` and `package.json` resolve
`@budgetr/core` from `../packages`, so move it back to `mobile/` before trying
to run it.

Its Home Screen widgets (`targets/widget/index.swift`) have no counterpart in
`apple/` yet. They are the reference for a native WidgetKit target.

`packages/core`, which it shared with the web app, is still live.
