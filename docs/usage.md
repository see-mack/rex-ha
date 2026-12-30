# Usage

[Back to the README](../README.md)

## Open the block

`rex do ha` opens it beside the pane you're in, and so does "Open Home Assistant" in the command palette (`Cmd+Shift+P`). To open it [with a key](configuration.md#open-it-with-a-key), add one line to your `init.lua`. In a terminal outside Rex, or to give it options, use the block's full name:

```sh
rex block new dev.thisischris.rex.ha.dashboard
```

The first line has the dashboard's name, says which part of a long list you see, and has a note when the block is offline, still connecting or on demo data.

## Keys and mouse

| Key | Mouse | Does |
| --- | --- | --- |
| `↑` `↓` or `k` `j` | Click a row, or scroll | Move |
| `Enter` or `Space` | Click a circle, a state or `▾` | Turn a light on or off, mute a speaker, play or pause Spotify, show or hide a line, use a device, or close and open a section |
| `.` | | Show all the keys for the row, if they don't fit on the last line. `Esc` or `.` closes them |
| `Shift`+`↑` `↓` | | Go to the previous or next section title, from any row |
| `/` | | [Filter](#filter) the rows |
| `x` | Click `(1 hidden)` | Hide a card of a dashboard, or show the hidden ones |
| `r` | | Read Home Assistant again |
| `q` | | Close |

The block handles the mouse itself, so hold `Shift` while you drag to select text.

If you move over 15 rows in under 5 seconds with the arrow keys, a tip shows how to jump between sections. It only shows once, which is also saved in `~/.config/rex-ha/settings.json`. To see it again, set `sections` to `false` there. `Esc` or a click closes it.

## Filter

`/` adds a line on top. Type a part of a name, and only the sections, cards and graph lines that match stay. It looks at names on the open tab, and at states such as `open`, `on` or `playing`, but not at numbers or hidden cards. A card that you found by its state stays until you change the text. Some of the words can be from the section: `office lamp` finds the lamp in the office.

`↓` or `Enter` goes to the results, which work as usual. A section that matches is closed, and opening it shows all its cards, without changing the normal list. `↑` from the first result, or `/`, goes back to the line. `Ctrl`+`G` leaves the filter and goes to the row in the normal list. `Ctrl`+`U` clears the text to type another one. `Esc` or `Ctrl`+`C` leaves the filter and goes back to where you were.

## Hide cards

Some cards are only useful in Home Assistant. Press `x` on a card to hide it here. Its section then says how many are hidden, such as `Music (1 hidden)`, while it is open. Click that, or press `x` on the section, to see them again, marked with `×`. Press `x` on one of those to unhide it. This never changes Home Assistant. Graphs can't be hidden, only their lines, with `Enter`.

Hidden cards are saved in `~/.config/rex-ha/settings.json`, so they stay hidden after a block is closed, and in every block with the same address and dashboard. A card is known by its section, its kind and its entity, and never by its position. If you rename its section, move it to another one or change what kind of card it is, it shows again. Cards that aren't on the dashboard any more are taken off the list the next time the block reads it, within a minute.

Closed sections are saved there too. A new block for the same address and dashboard starts with what you closed last, and blocks that are open keep their own. Opening a section in the filter doesn't count.
