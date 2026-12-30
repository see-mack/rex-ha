# rex-ha

A [Rex](https://www.superlogical.com/rex/docs) block that shows your Home Assistant dashboard as text. It reads the sections, cards and names from the dashboard you already have, draws its graphs in braille, and works with the keyboard and the mouse.

![The block with demo data](home-demo.png)

## Before you install

- It only works on a Mac, with Rex Server 1.1.0-preview.2 or later. It uses `python3` from Apple's Command Line Tools, which `xcode-select --install` installs.
- Not every Home Assistant card is supported. A card that the block can't show has a row that says so. See [Cards](docs/cards.md).
- Rex doesn't document its block API yet, so an update of Rex may break the block.

> **Nothing asks first, unless its card has a `confirmation`.** One press of `Enter` or one click can unlock a door or open a garage. See [how to add a confirmation](docs/cards.md#confirmation).

## Install

1. In a terminal inside Rex, download rex-ha to a folder that can stay where it is, and link it into Rex's configuration folder:

   ```sh
   git clone https://github.com/see-mack/rex-ha.git
   ```

   ```sh
   ln -s "$PWD/rex-ha/rex-ha" ~/.config/rex/rex-ha
   ```

2. Add these two lines to `~/.config/rex/init.lua`. The first loads the block. The second is optional and adds a command to open it, with any name you like:

   ```lua
   rex.plugin{ name = "rex-ha", module = "rex-ha" }
   require("rex-ha.action")("ha")
   ```

3. Load it, then open the block with the name you chose:

   ```sh
   rex config reload
   ```

   ```sh
   rex do ha
   ```

4. In Home Assistant, open your profile, then Security, and create a long-lived access token. The user must be an administrator.
5. In the block, enter the address you use in a browser, then the token. Or press `Tab` to look at demo data first.

The token is saved in the macOS Keychain. Any program that runs under your account can read it there, including other Rex blocks, so only install blocks you trust.

## More

- [Cards](docs/cards.md): what each card looks like, what is supported, and confirmations
- [Usage](docs/usage.md): keys and mouse, the filter, and hiding cards
- [Configuration](docs/configuration.md): another address or dashboard, and opening the block with a key
- [Update and remove](docs/update-and-remove.md)
- [Development](docs/development.md): how it reads Home Assistant, the files, and the tests

## License

[MIT](LICENSE)
