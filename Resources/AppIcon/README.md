# The app icon

- `artwork.png` — the picture the icon is made from, 1024×1024, made by Gaea on this Mac on 2026-11-29 through the
  pinned engine's `assets_image_generate` (`Tools/gaea/picture-check.py --model z-image-turbo`).
  - Model: Z-Image Turbo, served by Gaea. Its weights are under Apache-2.0, as Gaea states it (`made_with`:
    "Z-Image Turbo through Gaea (Apache-2.0)").
  - Prompt: "App icon artwork, centered single object: a translucent glass app window seen at a slight isometric
    angle, half of it drawn as a glowing cyan blueprint wireframe and half solid and finished, a small brass drafting
    compass resting across it, deep navy gradient background, soft studio lighting, clean minimal 3D render, no
    text, no letters, no logo"
  - Chosen from four candidates (two prompts, Z-Image Turbo and FLUX.2 Klein 4B). It's an original picture: it uses
    none of Craft Anything's or anyone else's brand assets.
- `AppIcon.icns` and `AppIcon-1024.png` — made from it by `swift Tools/icon/make-icon.swift` (a fixed crop, fitted to
  the macOS icon grid). Run that again after changing the artwork. The bundles (`Tools/make-app.sh`,
  `Tools/release.sh`) copy `AppIcon.icns` into `Contents/Resources` and name it in `CFBundleIconFile`.
