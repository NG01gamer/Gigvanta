# Interface icons

These are [Lucide](https://lucide.dev) icons (lucide-static 1.87.0, ISC licence,
see `LICENSE`), copied unchanged. The app draws them through
`qml/components/Icon.qml`, which reads the shapes from the generated
`qml/themes/Icons.qml` and tints them with the theme colour.

To add or update an icon, copy its SVG from lucide-static into this folder and
run:

    python3 assets/icons/ui/generate_icons_qml.py
