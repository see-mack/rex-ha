# Development

[Back to the README](../README.md)

## When it reads Home Assistant

Every 10 seconds, but only while a Rex app has a session open and the computer is awake. The app counts even when the block isn't on the screen. A sleeping Mac wakes up briefly every few minutes with its screen off, and the block does nothing then. It goes on when an app connects, or about a second after the Mac is really awake. While it waits, its `status` method says `paused`.

If the block is ever blank, run `rex server logs` to see why, and `rex config reload` to start it again.

## Files

| File | Has |
| --- | --- |
| [`rex-ha/init.lua`](../rex-ha/init.lua) | The block: devices, actions, keys and screen |
| [`rex-ha/action.lua`](../rex-ha/action.lua) | The command that opens the block, for your `init.lua` |
| [`rex-ha/client.lua`](../rex-ha/client.lua) | Requests to Home Assistant, the token, and whether anyone is watching |
| [`rex-ha/climate.lua`](../rex-ha/climate.lua) | Thermostats |
| [`rex-ha/weather.lua`](../rex-ha/weather.lua) | The weather and its forecast |
| [`rex-ha/graph.lua`](../rex-ha/graph.lua) | Histories and braille lines |
| [`rex-ha/dashboard.lua`](../rex-ha/dashboard.lua) | Makes the sections from a dashboard |
| [`rex-ha/conditions.lua`](../rex-ha/conditions.lua) | Decides which of a dashboard's cards show |
| [`rex-ha/settings.lua`](../rex-ha/settings.lua) | Saves which cards you hid, the sections you closed, the tips you saw and the address |
| [`rex-ha/confirm.lua`](../rex-ha/confirm.lua) | Reads which cards ask first, and writes the questions |
| [`rex-ha/setup.lua`](../rex-ha/setup.lua) | Asks for the address and the token |
| [`rex-ha/filter.lua`](../rex-ha/filter.lua) | Only leaves the rows that match what you type |
| [`rex-ha/tips.lua`](../rex-ha/tips.lua) | Tips that show once |
| [`rex-ha/dashboard.py`](../rex-ha/dashboard.py) | Reads the dashboard over a WebSocket |
| [`rex-ha/demo.lua`](../rex-ha/demo.lua) | The demo data |
| [`rex-ha/util.lua`](../rex-ha/util.lua) | Small helpers |

## Tests

```sh
tests/run
```

The tests use Rex's own Lua on a temporary server. They replace the block API and Home Assistant with stand-ins.

Tested with Rex Server 1.1.0-preview.4, Home Assistant 2026.12.4 and macOS 27.0.1.
