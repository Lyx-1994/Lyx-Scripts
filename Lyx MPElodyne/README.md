# Lyx MPElodyne

Edit MPE performances (Osmose, Seaboard, LinnStrument and others) in REAPER the way Melodyne edits audio. Every note is a ribbon: its path is the pitch, its thickness the pressure, and its colour comes from the colour map of your MIDI editor.

## Thanks to ＦＥＲＲＯ

The idea and the prototype are **ＦＥＲＲＯ**'s MPElodyne v0.6. This is a complete rewrite, but it would not exist without that script.

- The original, and the place to say thanks: **[MPElodyne on the REAPER forum](https://forum.cockos.com/showthread.php?p=2947323)**
- If you feel like donating to me, you are just as welcome to donate to ＦＥＲＲＯ.

This version is free and will never be sold.

## Requirements

- REAPER 7
- ReaImGui 0.10 or newer
- SWS 2.13 or newer, to hear notes without arming the track
- js_ReaScriptAPI (optional) for the colour map of the MIDI editor, and for keyboard focus as soon as the window opens

## Getting started

1. On the Osmose CE set External MIDI to `mpe`, choose **Osmose CE 49 play** as the MIDI input of a REAPER track, and record something.
2. Select the item and run `Lyx_MPElodyne.lua`. From then on the window follows whichever item you select. Running the action again closes it.
3. Click a note to hear it with its full expression. `Space` plays, `Z` frames the selected notes (or everything) and once more returns to the zoom from before, `?` lists every shortcut. Click one there to change it.

The keys used most sit under the left hand: `S` select, `D` draw, `F` smooth, `G` heal into one note. Below them `Z` zoom, `X` erase, `C` cut. Above them `Q` quantize and `W` Stretch / Lengthen.

If `Lyx_Open item editor.lua` is installed as well, one shortcut serves both: with anything but an MPE performance selected, the action opens the Item Editor. Settings > Open other items in the Item Editor turns that off.

## Which keyboard

Settings > Controller has Osmose, Seaboard, LinnStrument, Erae, Exquis and Continuum. In MPE mode they all send the same: channel 1 is the master, pressure is channel pressure, the third axis is CC 74, bends are ±48. Only the Continuum in MPE+ uses ±96. For anything else choose MPE Standard. The choice belongs to the take. Use as Default applies it to takes without settings of their own.

## What the Osmose sends, and where it shows

| Finger | MIDI | Here |
|---|---|---|
| Speed of the key going down | Velocity | Filled dots in the VELOCITY lane |
| Moving the key sideways | Pitch bend of that note | The path of the note, PITCH lane |
| Depth of the press | Channel pressure | Thickness of the ribbon, PRESSURE lane |
| Pressing on past the bottom | CC 74 | TIMBRE lane |
| Speed of the release | Release velocity | Hollow dots in the VELOCITY lane |

The bend range has to be the same in three places: `mpe bend range` on the Osmose, the instrument, and Settings > Bend Range here (±48 by default). If they differ, a bend of a whole tone comes out as another distance.

## Recipes

| Situation | What to do |
|---|---|
| Out of tune, but the vibrato should stay | Select, `R`. Each held pitch is corrected on its own, vibrato and slides stay |
| Too much slide at the start | Select, `⇧C` |
| Too much or too little vibrato | Select, drag the first knob below the note up or down. 0% is flat |
| The pitch wanders slowly | Drag the second knob (Drift), or use Drift in the PITCH card. It works on the pitch bend, not on a CC |
| A few cents higher or lower | `⌥↑` and `⌥↓`. The list of shortcuts (`?`) has a field for the amount of each, from −50 to +50 cents. With points of the pitch selected only those move |
| One note of a chord sticks out | Click it, drag the third knob (pressure) down |
| Uneven pressure | `F`, then paint over it |
| Silence a note for now | `M` |
| Redraw a stretch | Hold `⌥` in a lane and draw, a click adds a point. `⇧` makes it a line, the wheel bends it. On a note, `D` draws its pitch |
| A lane is too small to work in | Click an empty spot in it, or its name plate, and it takes the space of all four. Another click brings them back. `A` moves on to the next lane |
| Only a little closer to the grid | Set the strength with the Quantize slider in the toolbar, then `Q`. 50% goes half the way and can be repeated |
| Move everything after a point | Select a note, then Select All After in the toolbar, or the button next to it for the same pitch only. Without a selection it counts from the edit cursor. Both can have a shortcut |
| Copy to another take | `⌘C`, click the other item, place the edit cursor, `⌘V`. The clipboard lasts until REAPER quits. In a plain MIDI take the notes become MPE, so their expression is kept |
| Draw a lot | `D` keeps the pen in hand: notes on empty space, pitch on a note, values in the lanes. The toolbar has freehand and the line shapes |
| Transpose | Select, then −12, −1, +1 or +12 in the toolbar. With a stretch of pitch selected only that moves |
| Raise or lower a line | Drag the line, both ends come along |
| Bend a line | `⌘⌥` + drag on it. `⌘⌥` + double-click makes it straight again |
| Move several points | Drag a frame around them from an empty spot, then drag one of them, or use the arrow keys |
| One pitch inside a slide is off | `⇧S` finds the held pitches. Click that part and drag it |
| Turn a slide into notes | `⇧G`. The other way round is `G` |
| Cut a note in two | Mouse on the spot, `C`. If the note is selected, the whole selection is cut. Each part is named after its own pitch and sounds the same |
| Join notes | Select them, `G`. Gaps become slides, overlaps are averaged, the rest fades over. Notes that overlap by more than 70% count as a chord and stay apart |
| Edit another CC | Click the name of a lane and choose or type a CC. The first entry is always the lane's own source. Controllers that act on all notes, such as mod wheel, pedals and expression, are one curve for the take. A CC recorded on the channels of the notes is one curve per note. Every take remembers its own lanes |
| Ignore the grid once | Hold `⌃`, also halfway through a drag |
| Play the expression again | Select, `K`, and play along on the keyboard. Pitch and timing stay, only the expression is replaced. `K` keeps it, `Esc` drops it |
| Give a note the expression of another | `⌘⇧C`, select the others, `⌘⇧V` |
| Add vibrato or tremolo | `B`, adjust, Apply |
| Start from plain MIDI | Just draw. Each note gets a channel of its own |
| The instrument has no MPE | Right-click an empty spot > Convert to Single Channel |

## Scales and tunings

With a scale chosen, its keys light up on the keyboard at the left, the key note more than the rest, and the rows outside the scale are darker. With a tuning other than 12-TET, ticks on the keyboard show where each degree really sits, and a thin line shows it for the selected notes and the one under the mouse.

## Two switches worth knowing

- **Stretch / Lengthen** (toolbar) decides what happens to the expression when you drag the end of a note. Stretch scales it along. Lengthen keeps it and goes on with the value at that end. `⌘⌥` + drag uses the other one once.
- **Follow** decides what is shared with REAPER: playback, the project grid, the selection of the MIDI editor and its Mouse Modifiers. With the last one on, the mouse does what you set in REAPER. Only `⌥` in the lanes (the pen) and `⌃` (no snapping) stay as they are.

## Keyboard or instrument? The Keyboard Test (`⇧K`)

- Every card is one movement. Numbers that move while you play mean the keyboard sends it.
- **Test** on a card sends the signal straight to the instrument. If the keyboard sends it but Test makes no difference to the sound, the instrument does not support that movement.
- Below each key are three marks: bend, press, deep press. Play them all once. Marks that stay dark were not sent. Stuck keys, bouncing and gaps in the pressure are pointed out.

## Development

`lua test/engine_test.lua <seed> <count>` runs without REAPER and checks that writing MIDI back never changes a note that was not edited.
