# PCB Review

A personal macOS app (Swift/SwiftUI) for reviewing KiCad 10 board files.

Planned:
1. KiCad 10 `.kicad_pcb` / `.kicad_pro` / `.kicad_dru` reader
2. Board view with layer toggles
3. Deterministic DRC and JLCPCB / PCBWay fab-rule checks with clickable findings
4. Separately labeled AI review (the AI Review tab in the side panel)

## Layout

- `Sources/KiCadKit`: the reader library (no UI). Parses `.kicad_pcb`, `.kicad_pro` and `.kicad_dru` into a board model in absolute millimeter coordinates.
- `Sources/kicad-inspect`: a small command line tool that prints a summary of a board.
- `Sources/PCBReview`: the SwiftUI macOS app (board view, layers, inspector). Built only on macOS.
- `Tests/KiCadKitTests`: tests against the THRH_Node (Roomy v4) sample board.

```sh
swift test
swift run kicad-inspect Tests/KiCadKitTests/Fixtures/THRH_Node.kicad_pcb
```

## AI review

The AI Review tab sends a text summary of the open board to Claude (Anthropic's API) and lists
what it finds, apart from the deterministic findings. It needs an Anthropic API key, which the
app keeps in the login Keychain (Settings › AI Review). `swift run kicad-inspect <board> --ai-brief`
prints the exact summary that is sent.

## Running the app (macOS)

```sh
swift run PCBReview Tests/KiCadKitTests/Fixtures/THRH_Node.kicad_pcb
```

Or open `Package.swift` in Xcode and run the `PCBReview` scheme, then use File › Open Board (⌘O) or File › Open Recent.

Navigation: pinch, ⌘-scroll, ⌘+ (also ⌘ numpad + or ⌘⇧1) / ⌘− to zoom (a mouse wheel zooms directly), two-finger scroll, drag or the arrow keys to pan (Shift moves further), ⌘0 to fit, click to select, Esc to clear the selection.

- Tabs above the board: All active layers, then each copper layer (⌘1, ⌘2, …).
- Layers: green check marks switch layers on and off; click a color swatch to change its color (right-click to reset).
- View: rulers (⌘R, click a ruler to cycle mm → in → pt → mil, drag from a ruler to place a guide, drag a guide back onto its ruler to remove it, View › Clear All Guides), origin marker (click it to step the origin: file origin, lower left, lower right, center, upper right, upper left, back to the file origin), Flip X (⇧⌘X) and Flip Y (⇧⌘Y).
- Find (⌘F, above Measure in the left panel): a part by reference (U302) or value, or a net. Return zooms to the first match and flashes it, Edit › Find Next (⌘G) and Find Previous (⇧⌘G) step through the rest.
- Dimensions on User.Drawings: overall board size and mounting-hole spacing.
- Left panel: a viewfinder (drag the frame to move the view, double-click for zoom to fit and the default layers), and menus for the origin, the board material and the solder mask color (the file's, or what JLCPCB and PCBWay offer).
- 2D / 3D switch above the board. In 3D the viewfinder becomes a view cube: click a face to look from that side, the house returns to the home view, the eye switches between perspective and orthographic.
- File: Page Setup (⇧⌘P), Print (⌘P), and Export to PDF (true scale), PNG, SVG, HP-GL, GLB and USDZ.

## Design checks

The Findings panel (right side) runs deterministic checks when a board opens, in two clearly separate sections:

- **KiCad rules**: the board's own rules from the `.kicad_pro` (board setup minimums, net class clearances) and the `.kicad_dru` (custom rules, with the last matching rule winning as in KiCad). A custom rule whose condition uses something the checker does not understand is listed under "Rules not checked" instead of being guessed.
- **Fab limits**: JLCPCB or PCBWay, picked at the top of the panel. Each limit lives in a data file in `Sources/KiCadKit/Profiles/` with the fab's page, the wording on it and the date it was checked. Values not confirmed word for word give warnings, not errors, and so do silkscreen limits.

Checked: copper clearance (tracks, pads, vias, zone fills), hole to copper, hole to hole, copper to board edge, track width, via size, drill and annular ring, pad drill, slot width and annular ring, silkscreen line width and clearance to pads, text height and thickness, board thickness. Not checked yet: connectivity (unrouted nets), zone fill rules, courtyards and solder mask. Use KiCad's own DRC for those.

- **KiCad DRC cross-check**: the "Cross-check with KiCad DRC" button runs `kicad-cli pcb drc` (from KiCad in /Applications) on the same file and lists its violations, unconnected items and parity problems in a third section, so the two can be compared.

Click a finding to zoom to it. Checks › Previous / Next Finding (⌘↑ / ⌘↓), Run Tests Again (⇧⌘K, KiCad DRC included), Copy Findings as Text (⇧⌘C).

```sh
swift run kicad-inspect board.kicad_pcb --check jlcpcb   # or pcbway, or kicad
```

## Install the app

On the Mac, in Terminal, in the project folder:

```
./make-app.sh
```

This builds a release version, makes `PCB Review.app` with its icon and copies it to `/Applications`. Start it from Launchpad or the Applications folder, and keep it in the Dock (right-click its icon › Options › Keep in Dock). Run the script again after downloading a new version.
