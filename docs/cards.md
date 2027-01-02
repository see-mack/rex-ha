# Cards

[Back to the README](../README.md)

```
  ▾ Living room
    ○ Ceiling      Off
    ● Dimmer       ━━━━━━━━●─────  62%
❯   ▶ Spotify      Paper Lanterns · The Night Buses
                   1:42 ━━━●──── 3:58  volume 48%
    ● Speaker      48%   Playing
    ⬒ Shade left   50% open ·  1 0%   2 25%  [3 50%]  4 100%   batt low
```

- **Toggle:** for lights, plugs, switches and covers. `●` means on and `○` means off.
- **Covers:** `□` means fully open, `■` closed, and `⬒` anything in between.
- **Slider:** for a light card, or a light with a brightness slider on its tile.
- **Volume:** the level for a media player with volume buttons, or a slider for one with a volume slider. `←` and `→` change both. `○` means muted. Muting keeps the level.
- **Player:** what is playing, the elapsed time and the volume. It only offers what the player can do. `o` opens a list of speakers under it, and `b` its library, or your playlists for Spotify. In a list, `/` filters, `Enter` chooses and `Esc` closes.
- **Presets:** for blinds and other covers with favourite positions on their tile. The row starts with how open it is and what it's doing, such as `100% open`, `45% closing` or `closed`. Brackets mark the preset it's at or moving to. `←` and `→` choose the next preset in that direction, also from a position between two of them, and stop at the last one. In a narrow pane, only the position and the presets' numbers fit.
- **Thermostat:** `21.5°   Heating · now 20.4°` shows the target temperature, what the thermostat is doing and the temperature now. `●` means it is heating or cooling, and `○` that it is idle or off. `←` and `→` change the target, in the thermostat's own steps. With a target for heating and one for cooling, such as `[19.0°]  24.0°`, the left one is where heating starts and the right one where cooling starts. Brackets mark the one they change, and `Enter` or a click selects the other one. Modes, presets and fan speeds can't be changed here.
- **Weather:** the weather now, and the next days or hours under it, as many as fit. There is nothing to press.
- **Scripts, scenes and buttons:** the row says what `Enter` does: `Run`, `Activate` or `Press`. It happens at once, unless the card has a `confirmation`. While a script is busy, the row says `Running`. In Home Assistant, a tap on a script's tile opens its details first. A script that needs values, such as a message to send, gets none here.
- **Graph:** a row for each line, with the graph under them. `●` means the line is shown and `○` means it's hidden. The scale fits the lines that are shown. `s` switches a statistics graph with several units between one scale and split.

Spotify needs Home Assistant's Spotify integration and a Premium account. Home Assistant sets some limits:

- It lists the first 48 playlists.
- It only lists speakers that Spotify can see at the moment.
- When nothing is playing, all it can do is choose a speaker.
- It can't mute Spotify, so `m` sets the volume to 0 and remembers the level.

Locks and alarms show their state, with `■` for closed or secured and `□` for the rest.

## What it takes from the dashboard

The block takes the dashboard as it is: one row for each card, in its order, with its names and texts. Only batteries and the cards you [hide](usage.md#hide-cards) are different. It looks for changes once a minute, or when you press `r`, and never changes the dashboard. Reading it needs `/usr/bin/python3`, which comes with Apple's Command Line Tools.

- **Views** are tabs, on a line under the title when there is more than one. `[` and `]` change the tab, or click it. Subviews and views for other users aren't there.
- **Conditions** (`visibility`, conditional cards and `disabled`) hide cards, sections and badges, as in Home Assistant. They are checked every 10 seconds, for the user that the token belongs to. Home Assistant checks the ones that only it can, such as templates and the sun. While an answer isn't known, the card is hidden. A condition on the screen's width counts 8 pixels for each column, and other media queries never match. A location condition works with states and zones, but not with areas, floors, labels or the active zone.
- **Headings** start a section. Their entity badges are next to the title, with a name, because there are no icons here.
- **Tiles** say what they say in Home Assistant, such as `Open · 100%`. `state_content` and `hide_state` work. Sensors and other entities that can't be controlled are only shown. A cover with presets says `100% open` before them instead.
- **Tile features** that work: toggle, light brightness, target temperature, favourite positions, and volume buttons with their step. A cover without buttons still opens and closes with `Enter`, because there is no details window.
- **Media control cards** show the title, the line under it and the time, which you can click. The volume comes after the time, in grey, because Home Assistant only shows it in the details window. The keys for volume, speakers and the library work here, and the last line shows the speaker, if it's wide enough or after `.`.
- **Batteries:** a cover or lock shows its battery at the end of its row: always if it is a percentage, and otherwise only when it's low. Home Assistant doesn't do that. The battery is found through the device that both belong to, never by its name, and only if that device has one battery and one such cover or lock. A battery's own row is then hidden, unless the other row is on another tab, is hidden or has no state.
- **Thermostat cards** and tiles with a target temperature can change it. A tile without one is only shown.
- **Weather forecast cards** show the days or hours that the card asks for, with its number of them. Its second number can be another attribute, such as the wind. The forecast is read again every 5 minutes.
- **Graphs** cover the hours or days that the card says. A history graph has a chart for each unit. A statistics graph shows averages for each period, on one scale, and can be split by unit. Where lines meet in one character, it is grey. While a line's row is selected, the other lines are muted, and give way where they meet it.
- **Entity filters** show a row for each entity that passes now, by `conditions` or the older `state_filter`, also inside a graph. The badge version isn't there.
- **Statistic cards** show their average, minimum, maximum or change over their period, and read it again every 5 minutes. A period from the energy dashboard's date picker doesn't work. A week starts when Home Assistant's server says so.

## Confirmation

> **Nothing asks first, unless its card has a `confirmation`.** That includes locks, garage doors, gates, alarms and scripts: one press of `Enter`, or one click on the icon or the state, unlocks the door or opens the garage. In Home Assistant, a tap on such a tile opens its details first, so this is easier to do by accident here. Add a `confirmation` to each card that should ask, as below. Then both ask first.

To add one, edit the card in Home Assistant, choose "Show code editor", and add `confirmation` to its action:

```yaml
type: tile
entity: cover.garage_door
icon_tap_action:
  action: toggle
  confirmation: true
```
