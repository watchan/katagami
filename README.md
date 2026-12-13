# Katagami

A macOS app for drafting sewing patterns in 2D, stitching them together, draping them on a parametric 3D body, and printing them at full scale. *Katagami* (型紙) is Japanese for "sewing pattern".

![Before sewing, after draping, and the strain view](docs/screenshot.png)

> **Early stage.** The built-in patterns are calculated starting points and have not been test-sewn yet, and the fabric properties are not measured from real fabric. Make a test garment in inexpensive fabric before cutting the real thing.

## Features

- **Draft** — edit points and curves, set exact lengths, darts, per-edge seam allowances, symmetric and linked mirror editing
- **Sew** — click two edges to join them; differences in length are shown
- **Drape** — cloth simulation. Edit the pattern or the body while the garment is worn, and see where the fabric is stretched
- **Fabric** — eight presets from jersey to leather, with adjustable drape and surface (weave, yarn size, relief, shine, fuzz)
- **Body** — generated from height, bust, waist, hips and other measurements
- **Templates** — a T-shirt and a skirt drafted for the body you enter
- **Sofa covers** — enter the measurements of a corner sofa-bed and get fitted covers for the arms, backrest, seats and cushions, checked in 3D on the sofa itself
- **Print** — full-scale PDF, tiled on A4 or as one large page, with seam allowances, notches, grainlines and fold lines

Not there yet: bag and trouser templates, buttons and zippers, posing, internal cutouts, US Letter tiling.

![Jersey, broadcloth, wool, denim, satin, interfaced cotton, linen and leather](docs/fabrics.png)

## Build

Requires macOS 14 or later and Xcode 16 or later (tested on Apple Silicon). There are no third-party dependencies.

```sh
git clone https://github.com/watchan/katagami.git
cd katagami
./build.sh
open dist/Katagami.app
```

## Getting started

1. The app opens with a T-shirt pattern. Press `Space` to sew and drape it.
2. Move points in the pattern on the left with the Select tool; the garment updates as you go.
3. Export a full-scale PDF from the File menu.

| Key | Action | Key | Action |
|---|---|---|---|
| `Q` | Select | `Space` | Drape / pause |
| `W` | Add point | `A` | Reset to before sewing |
| `E` | Curve / straight | `S` | Show strain |
| `R` | Sew | `D` | Show body |
| `T` | Pen | `F` | Fit both views |
| `G` | Rectangle | `X` | Delete |

| Mouse | Pattern | 3D view |
|---|---|---|
| Left-drag | Move points and pieces; pan from empty space | Orbit from empty space; pulls the fabric while draping; while stopped, moves a piece or garment as it is |
| Right-drag | Pan | Orbit |
| Middle-drag | Pan | Pan |
| Wheel | Zoom | Zoom in on the fabric under the pointer |

Everything can be done with the mouse alone; the shortcuts are there to speed things up.

## Development

| Path | Contents |
|---|---|
| `KatagamiCore/Model` | Pieces, seams, fabrics and body measurements. Units are cm. Files are JSON with the extension `.katagami` |
| `KatagamiCore/Editing` | Editing operations, applied to symmetric and linked counterparts together |
| `KatagamiCore/Geometry` | Curves, seam allowances, triangulation, meshing |
| `KatagamiCore/Body` | Body built from measurements (a distance field shared by rendering and collision) |
| `KatagamiCore/Solver` | Cloth simulation (XPBD, CPU). Garments are sewn from the inside out |
| `KatagamiCore/Templates` | T-shirt and skirt templates |
| `KatagamiCore/Sofa` | Sofa measurements, cover patterns and the 3D form they are fitted on |
| `KatagamiCore/Exporter` | Full-scale PDF |
| `KatagamiCore/Renderer` | Metal renderer |
| `Katagami` | The app |
| `katacheck` | Headless checks |

Please run the checks after making changes. They write drape images and PDFs to `out/`.

```sh
mkdir -p out && swift run -c release katacheck out
```

Bug reports and suggestions are welcome in Issues.

## License

[GNU General Public License v3.0 or later](LICENSE). Copyright (C) 2026 watchan

This software comes with no warranty. The license does not apply to the patterns you print or the garments you make.
