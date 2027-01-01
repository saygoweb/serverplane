# ServerPlane logo

Rack units streaming into a folded dart. The dart and the blue (`#4aa6d6`) come
from the SayGoWeb symbol.

The SVGs are the source artwork. The lettering is Manrope 700 (SIL Open Font
License), already converted to outlines, so no font is needed.

| File | Use |
|---|---|
| `serverplane-logo-*.svg` | Mark with name |
| `serverplane-mark-*.svg` | Mark alone |
| `serverplane-favicon.svg` | Simplified mark for 32px and below |
| `favicon.ico` | 16, 32 and 48px |

Variants: `color` for light backgrounds, `on-dark` for navy or black, `white`
for any other coloured background, `black` for one-colour print.

Colours: `#4aa6d6` and `#1f6f9f` for the mark, `#16303f` for "Server" and
`#1f6f9f` for "Plane". On dark: `#8fcbe8`, `#4aa6d6` and white.

`png/serverplane-mark-512.png` is the colour mark for avatars and app icons.

## In the panel

The panel uses `serverplane-mark-white.svg` and `favicon.ico`, with the name as
HTML text in Manrope 700. The mark is white because the panel themes use black,
blue, green, red and yellow backgrounds.

## The font subset

`font/` holds the full Manrope variable font and its licence, `OFL.txt`, from
[google/fonts](https://github.com/google/fonts/tree/main/ofl/manrope).
`serverplane-name.woff2` is cut from it: weight 700, with only the letters of
"ServerPlane". To rebuild it, run this from the repository root:

```sh
tmp=$(mktemp -d)
uvx --from 'fonttools[woff]' fonttools varLib.instancer 'design/logo/font/Manrope[wght].ttf' \
    wght=700 -o "$tmp/Manrope-700.ttf"
uvx --from 'fonttools[woff]' pyftsubset "$tmp/Manrope-700.ttf" --text=ServerPlane --flavor=woff2 \
    --layout-features=kern --name-IDs='*' --output-file="$tmp/serverplane-name.woff2"
```

Then copy it over every `serverplane-name.woff2` in the tree.
`test/ci/brand-assets.t` checks that the copies match.

The font was first downloaded with:

```sh
base=https://raw.githubusercontent.com/google/fonts/main/ofl/manrope
curl -fsSL -o 'design/logo/font/Manrope[wght].ttf' "$base/Manrope%5Bwght%5D.ttf"
curl -fsSL -o design/logo/font/OFL.txt "$base/OFL.txt"
```
