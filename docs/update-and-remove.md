# Update and remove

[Back to the README](../README.md)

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
