# Configuration

[Back to the README](../README.md)

## Addresses and tokens

The first block asks for an address and a token. It tries the token first, and only saves one that works. The user must be an administrator, because the block reads devices through `/api/template`.

After that, new blocks open the same address without asking. To open another one, or to keep a block on one address, add the `url` option:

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

## Open it with a key

In `~/.config/rex/init.lua`, add a line under the two from the [install steps](../README.md#install), with any key you like and the name you chose:

```lua
rex.bind("ctrl+shift+h", "ha")
```

Then run `rex config reload`.

## Write the open command yourself

The line `require("rex-ha.action")("ha")` is only there for convenience: it loads [`rex-ha/action.lua`](../rex-ha/action.lua), which does the work of registering the action. You can also leave it out and write the code in your `init.lua` yourself. [Rex's docs on custom actions](https://www.superlogical.com/rex/docs/customize/actions) describe how, and the `flavor` to open is `dev.thisischris.rex.ha.dashboard`.
