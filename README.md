# rex-ha

A [Rex](https://www.superlogical.com/rex/docs) block that shows a Home Assistant dashboard as text, written in Lua. It has the dashboard's own sections, cards and names, with graphs in braille, and works with the keyboard and the mouse. The first line has the dashboard's name, says which part of a long list you see, and has a note when the block is offline, still connecting or on demo data.

![The block with demo data](home-demo.png)

**It only works on a Mac.** It keeps the token in the macOS Keychain, and uses the Mac's own `curl` and `python3`. The last one comes with Apple's Command Line Tools, which `xcode-select --install` installs.

| | Needs | Tested with |
| --- | --- | --- |
| Rex Server | 1.1.0-preview.2 or later | 1.1.0-preview.4 |
| Home Assistant | A dashboard with cards, and an administrator's token | 2026.12.4 |
| macOS | | 27.0.1 |

Rex doesn't document its block API yet, so an update of Rex may break the block.

## Install

Run these commands in a terminal inside Rex. 

Download rex-ha to a folder that can stay where it is. Rex loads the block from there.

```sh
git clone https://github.com/see-mack/rex-ha.git
```

```sh
cd rex-ha
```

Link the block into Rex's configuration folder:

```sh
ln -s "$PWD/rex-ha" ~/.config/rex/rex-ha
```

Add these two lines to `~/.config/rex/init.lua`. The first loads the block. The second line is optional and adds a command to open it. Feel free to change the shortcut name to whatever you'd prefer.

```lua
rex.plugin{ name = "rex-ha", module = "rex-ha" }
require("rex-ha.action")("ha")
```

The second line is only there for convenience: it loads [`rex-ha/action.lua`](rex-ha/action.lua), which does the work of registering the action. You can also leave it out and write the code in your `init.lua` yourself. [Rex's docs on custom actions](https://www.superlogical.com/rex/docs/customize/actions) describe how, and the `flavor` to open is `dev.thisischris.rex.ha.dashboard`.

Load it and then open the block with the name you chose.

```sh
rex config reload
```

```sh
rex do ha
```

The rex-ha setup process will ask for your Home Assistant address and token. It's important to note that any block running under rex will have access to this value via the keychain as well. Press `Tab` for demo data instead.

It opens beside the pane you're in. "Open Home Assistant" in the command palette (`Cmd+Shift+P`) does the same. In a terminal outside Rex, or to give it options, use the block's full name:

```sh
rex block new dev.thisischris.rex.ha.dashboard
```

### Open it with a key

Add a line under the other two, with any key you like and the name you chose:

```lua
rex.bind("ctrl+shift+h", "ha")
```

Then run `rex config reload`.

## Update

In the folder you downloaded:

```sh
git pull
```

```sh
rex config reload
```

## Remove

1. Close the blocks, and take the lines you added out of `~/.config/rex/init.lua`.
2. Remove the link, which leaves the downloaded folder alone, and reload:

   ```sh
   rm ~/.config/rex/rex-ha
   ```

   ```sh
   rex config reload
   ```

3. Delete the token from the Keychain. Each address has one, so repeat this until it says that the item can't be found:

   ```sh
   security delete-generic-password -s rex-ha
   ```

   You can also remove the token for a specific Home Assistant server using the address:

   ```sh
   security delete-generic-password -s rex-ha -a http://homeassistant.local:8123
   ```

4. In Home Assistant, delete the token under your profile, Security.
5. Delete the downloaded folder, and `~/.config/rex-ha`, which has your settings.

## Connect to Home Assistant

1. In Home Assistant, open your profile, then Security, and create a long-lived access token. The user must be an administrator, because the block reads devices through `/api/template`.
2. Open the block, type the address that you use in a browser, and press `Enter`.
3. Paste the token and press `Enter`. It shows as dots. The block tries it first, and only saves one that works.

The next blocks open the same address without asking. To open another one, or to keep a block on one address, add the `url` option:

```sh
rex block new dev.thisischris.rex.ha.dashboard '{"url":"http://homeassistant.local:8123"}'
```

Each address has its own token, in the macOS Keychain under the name `rex-ha`, and a token is never sent to another address. The address is saved in `~/.config/rex-ha/settings.json`. If Home Assistant rejects the token later, press `r` to enter a new one. The block's `setup` method opens the same screen at any time, and `'{"demo":true}'` opens the demo data.

The block never shows or logs the token, only saves it in the Keychain, and passes it to curl on standard input, not in the command line. With an `http://` address the token crosses your network unencrypted, so use `https://` if you have it.

## Which dashboard

The block shows the dashboard that Home Assistant opens for the token's user. That is the one set in the user's profile, or else the default for everyone. Home Assistant makes some pages itself, such as its Home, and those have no cards to read. The block then shows the first dashboard that has them.

To choose another one, add the `dashboard` option. Its name is the last part of the dashboard's address:

```sh
rex block new dev.thisischris.rex.ha.dashboard '{"url":"http://homeassistant.local:8123","dashboard":"dashboard-home"}'
```

The choice is made when the block opens. To follow a new default, open the block again.

## Cards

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
- **Slider:** for a light with a brightness slider on its tile.
- **Volume:** the level for a media player with volume buttons, or a slider for one with a volume slider. `←` and `→` change both. `○` means muted. Muting keeps the level.
- **Player:** what is playing, the elapsed time and the volume. It only offers what the player can do. `o` opens a list of speakers under it, and `b` its library, or your playlists for Spotify. In a list, `/` filters, `Enter` chooses and `Esc` closes.
- **Presets:** for blinds and other covers with favourite positions on their tile. The row starts with how open it is and what it's doing, such as `100% open`, `45% closing` or `closed`. Brackets mark the preset it's at or moving to. `←` and `→` choose the next preset in that direction, also from a position between two of them, and stop at the last one. In a narrow pane, only the position and the presets' numbers fit.
- **Scripts, scenes and buttons:** the row says what `Enter` does: `Run`, `Activate` or `Press`. It happens at once, unless the card has a `confirmation`. While a script is busy, the row says `Running`. In Home Assistant, a tap on a script's tile opens its details first. A script that needs values, such as a message to send, gets none here.
- **Graph:** a row for each line, with the graph under them. `●` means the line is shown and `○` means it's hidden. The scale fits the lines that are shown. `s` switches a statistics graph with several units between one scale and split.

Spotify needs Home Assistant's Spotify integration and a Premium account. Home Assistant sets some limits:

- It lists the first 48 playlists.
- It only lists speakers that Spotify can see at the moment.
- When nothing is playing, all it can do is choose a speaker.
- It can't mute Spotify, so `m` sets the volume to 0 and remembers the level.

Locks and alarms show their state, with `■` for closed or secured and `□` for the rest.

## What it takes from the dashboard

The block takes the dashboard as it is: one row for each card, in its order, with its names and texts. Only batteries and the cards you hide are different, as described below. It looks for changes once a minute, or when you press `r`, and never changes the dashboard. Reading it needs `/usr/bin/python3`, which comes with Apple's Command Line Tools.

- **Views** are tabs, on a line under the title when there is more than one. `[` and `]` change the tab, or click it. Subviews and views for other users aren't there.
- **Conditions** (`visibility`, conditional cards and `disabled`) hide cards, sections and badges, as in Home Assistant. They are checked every 10 seconds, for the user that the token belongs to. Home Assistant checks the ones that only it can, such as templates and the sun. While an answer isn't known, the card is hidden. A condition on the screen's width counts 8 pixels for each column, and other media queries never match. A location condition works with states and zones, but not with areas, floors, labels or the active zone.
- **Headings** start a section. Their entity badges are next to the title, with a name, because there are no icons here.
- **Tiles** say what they say in Home Assistant, such as `Open · 100%`. `state_content` and `hide_state` work. Sensors and other entities that can't be controlled are only shown. A cover with presets says `100% open` before them instead.
- **Tile features** that work: toggle, light brightness, favourite positions, and volume buttons with their step. A cover without buttons still opens and closes with `Enter`, because there is no details window.
- **Media control cards** show the title, the line under it and the time, which you can click. The volume comes after the time, in grey, because Home Assistant only shows it in the details window. The keys for volume, speakers and the library work here, and the last line shows the speaker, if it's wide enough or after `.`.
- **Batteries:** a cover or lock shows its battery at the end of its row: always if it is a percentage, and otherwise only when it's low. Home Assistant doesn't do that. The battery is found through the device that both belong to, never by its name, and only if that device has one battery and one such cover or lock. A battery's own row is then hidden, unless the other row is on another tab, is hidden or has no state.
- **Graphs** cover the hours or days that the card says. A history graph has a chart for each unit. A statistics graph shows averages for each period, on one scale, and can be split by unit. Where lines meet in one character, it is grey. While a line's row is selected, the other lines are muted, and give way where they meet it.
- **Entity filters** show a row for each entity that passes now, by `conditions` or the older `state_filter`, also inside a graph. The badge version isn't there.
- **Statistic cards** show their average, minimum, maximum or change over their period, and read it again every 5 minutes. A period from the energy dashboard's date picker doesn't work. A week starts when Home Assistant's server says so.

### Hide cards

Some cards are only useful in Home Assistant. Press `x` on a card to hide it here. Its section then says how many are hidden, such as `Music (1 hidden)`, while it is open. Click that, or press `x` on the section, to see them again, marked with `×`. Press `x` on one of those to unhide it. This never changes Home Assistant. Graphs can't be hidden, only their lines, with `Enter`.

Hidden cards are saved in `~/.config/rex-ha/settings.json`, so they stay hidden after a block is closed, and in every block with the same address and dashboard. A card is known by its section, its kind and its entity, and never by its position. If you rename its section, move it to another one or change what kind of card it is, it shows again. Cards that aren't on the dashboard any more are taken off the list the next time the block reads it, within a minute.

Closed sections are saved there too. A new block for the same address and dashboard starts with what you closed last, and blocks that are open keep their own. Opening a section in the filter doesn't count.

## Keys and mouse

| Key | Mouse | Does |
| --- | --- | --- |
| `↑` `↓` or `k` `j` | Click a row, or scroll | Move |
| `Enter` or `Space` | Click a circle, a state or `▾` | Turn a light on or off, mute a speaker, play or pause Spotify, show or hide a line, use a device, or close and open a section |
| `.` | | Show all the keys for the row, if they don't fit on the last line. `Esc` or `.` closes them |
| `Shift`+`↑` `↓` | | Go to the previous or next section title, from any row |
| `/` | | Filter the rows, see below |
| `x` | Click `(1 hidden)` | Hide a card of a dashboard, or show the hidden ones |
| `r` | | Read Home Assistant again |
| `q` | | Close |

The block handles the mouse itself, so hold `Shift` while you drag to select text.

If you move over 15 rows in under 5 seconds with the arrow keys, a tip shows how to jump between sections. It only shows once, which is also saved in `~/.config/rex-ha/settings.json`. To see it again, set `sections` to `false` there. `Esc` or a click closes it.

## Filter

`/` adds a line on top. Type a part of a name, and only the sections, cards and graph lines that match stay. It looks at names on the open tab, and at states such as `open`, `on` or `playing`, but not at numbers or hidden cards. A card that you found by its state stays until you change the text. Some of the words can be from the section: `office lamp` finds the lamp in the office.

`↓` or `Enter` goes to the results, which work as usual. A section that matches is closed, and opening it shows all its cards, without changing the normal list. `↑` from the first result, or `/`, goes back to the line. `Ctrl`+`G` leaves the filter and goes to the row in the normal list. `Ctrl`+`U` clears the text to type another one. `Esc` or `Ctrl`+`C` leaves the filter and goes back to where you were.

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

## When it reads Home Assistant

Every 10 seconds, but only while a Rex app has a session open and the computer is awake. The app counts even when the block isn't on the screen. A sleeping Mac wakes up briefly every few minutes with its screen off, and the block does nothing then. It goes on when an app connects, or about a second after the Mac is really awake. While it waits, its `status` method says `paused`.

If the block is ever blank, run `rex server logs` to see why, and `rex config reload` to start it again.

## Files

| File | Has |
| --- | --- |
| `rex-ha/init.lua` | The block: devices, actions, keys and screen |
| `rex-ha/action.lua` | The command that opens the block, for your `init.lua` |
| `rex-ha/client.lua` | Requests to Home Assistant, the token, and whether anyone is watching |
| `rex-ha/graph.lua` | Histories and braille lines |
| `rex-ha/dashboard.lua` | Makes the sections from a dashboard |
| `rex-ha/conditions.lua` | Decides which of a dashboard's cards show |
| `rex-ha/settings.lua` | Saves which cards you hid, the sections you closed, the tips you saw and the address |
| `rex-ha/confirm.lua` | Reads which cards ask first, and writes the questions |
| `rex-ha/setup.lua` | Asks for the address and the token |
| `rex-ha/filter.lua` | Only leaves the rows that match what you type |
| `rex-ha/tips.lua` | Tips that show once |
| `rex-ha/dashboard.py` | Reads the dashboard over a WebSocket |
| `rex-ha/demo.lua` | The demo data |
| `rex-ha/util.lua` | Small helpers |

## Tests

```sh
tests/run
```

The tests use Rex's own Lua on a temporary server. They replace the block API and Home Assistant with stand-ins.

## License

[MIT](LICENSE)
