# FFXI Ashita v4 Addons

Custom addons for [Ashita v4](https://www.ashitaxi.com/), the Final Fantasy XI launcher.

ChatLog, ItemLog and DamageLog are floating windows that share the same look and controls:

- Drag the title bar to move a window, and drag an edge or corner to resize it
- Right-click inside a window for quick toggles
- Open the full settings window from the right-click menu or with `/<addon> settings`
- Colors, transparency and font size can be customized in every addon
- Settings, including window position and size, are saved per character
- Each addon is fully standalone, so install only the ones you want
- Added full font settings to all addons. Much cleaner text than the original.

## Installation

1. Download the addon you want from the [Releases](https://github.com/Harfainx/FFXI-AshitaV4/releases) page. Only the newest release of each addon is kept.
2. Extract the addon's folder (for example `ChatLog`) into your `Ashita/addons/` folder.
3. In game, type `/addon load ChatLog` (or `ItemLog` / `DamageLog`).
4. To load it automatically, add the same line to your Ashita startup script, such as `scripts/default.txt`.

## ChatLog

| Created by | [Harfainx](https://github.com/Harfainx) |
| :--------- | :-------------------------------------- |
| Version    | 2.5.0                                   |

A floating chat window for the channels that matter, with a customizable status bar.

**Features**

- Shows Say, Party, Linkshell, Linkshell 2, Unity, Tell, Shout, Yell, emotes and system messages, each with its own toggle and color
- Status bar with position, inventory (colored as it fills), EXP, job points, merit points, and EXP/CP per minute
- Translates auto-translate phrases, item links and key item links
- Optional timestamps and adjustable history length
- Log Blocking tab hides chosen messages from the game's own log window: any chat channel, EXP/LP/CP gains, gil obtained, merit and job point gains, EXP/CP/LP chains, Sparks of Eminence, and RoE messages. No need to change anything in the game's filters.
- Filter for each type of message. Toggle the filter option on or off to hide the filter controls.

**Commands** (`/chatlog` or `/cl`)

| Command             | Description                                 |
| :------------------ | :------------------------------------------ |
| `/chatlog clear`    | Clears the current chat history             |
| `/chatlog settings` | Opens the settings window                   |
| `/chatlog debug`    | Toggles debug output showing each chat mode |

**Screenshots**

| Screen                | Image                                                             |
| :-------------------- | :---------------------------------------------------------------- |
| Main window           | ![Main window](/images/ChatLog/ChatLog-Main.png)                  |
| Appearance settings   | ![Appearance settings](/images/ChatLog/ChatLog-Settings.png)      |
| Color settings        | ![Color settings](/images/ChatLog/ChatLog-ChatColors.png)         |
| Log blocking settings | ![Log blocking settings](/images/ChatLog/ChatLog-LogBlocking.png) |

## ItemLog

| Created by | [Harfainx](https://github.com/Harfainx) |
| :--------- | :-------------------------------------- |
| Version    | 1.4.0                                   |

A floating item window that watches your inventory, gil, treasure pool, and recent drops.

**Features**

- Inventory count (colored as it fills) and current gil, each with its own toggle
- Treasure pool that only appears when something is in it, sized to show every item along with the current winning lot
- Recent drop history (1 to 50 entries), optionally including party members' drops and gil
- Log Blocking tab hides items found, items obtained, and gil obtained messages from the game's own log window

**Commands** (`/itemlog` or `/il`)

| Command             | Description                    |
| :------------------ | :----------------------------- |
| `/itemlog clear`    | Clears the recent drop history |
| `/itemlog settings` | Opens the settings window      |

**Screenshots**

| Screen                   | Image                                                                    |
| :----------------------- | :----------------------------------------------------------------------- |
| Main window and settings | ![Main window and settings](/images/ItemLog/ItemLog-MainAndSettings.png) |

## DamageLog

| Created by | [Harfainx](https://github.com/Harfainx) |
| :--------- | :-------------------------------------- |
| Version    | 1.3.0                                   |

A floating damage window that tracks your damage, or your whole party's.

**Features**

- Total damage and DPS for each player, sorted from highest to lowest
- Melee breakdown: normal hits, critical hits and rate, misses and rate, and hits per round
- Weaponskill, job ability and spell damage with totals and the last hit
- Every section can be shown or hidden

**Commands** (`/damagelog` or `/dml`)

| Command               | Description               |
| :-------------------- | :------------------------ |
| `/damagelog clear`    | Clears all damage data    |
| `/damagelog settings` | Opens the settings window |

**Screenshots**

| Screen      | Image                                                |
| :---------- | :--------------------------------------------------- |
| Main window | ![Main window](/images/DamageLog/DamageLog-Main.png) |

## License

See [LICENSE](LICENSE).
