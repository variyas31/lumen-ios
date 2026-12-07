# Lumen brand kit: "Last Line"

**Idea.** A three-line news brief whose last line stops early, and in the space where the text would have carried on, the sun comes up. It says two things: the story is short (60-second briefs), and what's left is clarity ("lumen" = a unit of light). It doesn't depend on the name, so it survives a rename.

## Contents
| Path | What it is |
|---|---|
| `icon/AppIcon.icon/` | Icon Composer bundle (Liquid Glass, iOS 26+). Two groups: Sun (front), Lines (back). Background fill is an automatic gradient from the accent #1F4FD8; dark uses near-black. **Open it in Icon Composer once and save it**: `icon.json` was written by hand, so if Icon Composer refuses it, make a new file and drag in `icon/layers/1_lines.svg` and `2_sun.svg`. Set the background to a gradient from #2C5CF0 to #0E1C5A. |
| `icon/layers/` | The layer SVGs, 1024 canvas, no background or effects (Apple's export rules). |
| `icon/png/AppIcon-1024-{light,dark,tinted}.png` | Flattened 1024 px icons (App Store, asset-catalog fallback, marketing). |
| `Assets.xcassets/` | Drop-in catalog: `AppIcon` (light/dark/tinted), `LaunchMark` + `LaunchBackground`, `BrandMark`, `BrandMarkTemplate` (template rendering for widgets/tinted), `Wordmark`, `BrandDawn`, `BrandNight`, `AccentColor`. Vector SVGs with preserved vector data. |
| `mark/` | The glyph without the tile, for the launch screen, widgets and empty states. |
| `wordmark/` | Custom monoline lowercase "lumen" with a rising-sun full stop. Drawn as paths, no font licence needed (New York / SF can't be used as a logo outside Apple UI). `lockup-*.png` shows mark + wordmark. |
| `brand-tokens.json` | Brand colours with contrast ratios. |
| `directions/` | The other directions that were considered. |
| `scripts/` | `make_brand_kit.py <brand_dir> <xcassets_dir>` regenerates everything (needs `pip install cairosvg`). |

## Wiring into the app (build thread)
1. Either drag `icon/AppIcon.icon` into the Xcode target (it replaces the asset-catalog icon), or keep the `AppIcon.appiconset` from `Assets.xcassets`. Don't ship both named AppIcon.
2. Move `Assets.xcassets` to `ios/App/Resources/` (already a source path in `project.yml`).
3. Launch screen in `project.yml`: `UILaunchScreen: { UIImageName: LaunchMark, UIColorName: LaunchBackground, UIImageRespectsSafeAreaInsets: true }`.
4. Widgets: use `Image("BrandMarkTemplate")` so it follows the tinted/clear home screen; the full-colour `BrandMark` is for the app.

## Rules
- Minimum size: tile icon has no limit; bare mark 16 pt; wordmark 64 pt wide.
- Clear space around the mark = the height of one line (76/1024 of the tile).
- The sun is the only warm colour in the brand. Use it once per screen at most. It's never used for text, claim labels or breaking news (that stays red #C8102E).
- Don't rotate the lines, centre them, or put the sun on the left: the meaning is "the text ends, then light".
- Original artwork; checked against Inshorts (red tile), Apple News (red/white N), Google News (multicolour stacked cards) and Flipboard/SmartNews. None share the paragraph-plus-sun idea.
