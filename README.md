# MissingBuffs

A World of Warcraft: Forever addon. It shows a bar of icons for the buffs you want to keep up, and lights an
icon up (with an optional sound and message) when that buff is missing.

> Early test version. Built and tested against the Forever client, build 1.60.1 (Interface `16001`).

## Features

- Drag a **spell** from the spellbook or an **item** from your bags onto the bar to track its buff.
- **Weapon enchants** (rogue poisons, shaman imbues, sharpening stones, oils, firestones): tracked on your
  weapons, since they aren't auras. An entry is active when either hand has a temporary enchant.
- Layout: horizontal or vertical, 1 to 12 icons, up to 3 rows (or columns), adjustable spacing and size,
  collapse mode that packs the visible icons to the left, center or right.
- Looks: three border styles (Flat, Action bar, Cooldown Manager) and visual alerts named after the built-in
  Cooldown Manager's: Marching Ants and Flash, each in default, cyan, red, green and blue, or none.
- **Combat Only**: while configuring, right-click an icon and press "Combat Only" to show it only in combat
  (a crossed-swords badge marks these icons in the config).
- **Minimap button**: click it to open or close the config, drag it around the minimap. `/mb minimap`
  hides or shows it.
- Sound and text alerts, each with its own switch.
- Settings are saved per character, and old data is upgraded automatically (see `SETTINGS_VERSION`).

## Install

Copy this folder to `<World of Warcraft>\_forever_\Interface\AddOns\MissingBuffs`. The folder has to be named
exactly `MissingBuffs` and contain `MissingBuffs.toc`. If the game lists it as out of date, tick
"Load out of date AddOns".

## Use

`/mb config` opens the settings window and edit mode. Drag spells or items onto the bar, drag an icon off to
remove it, drag the handle above the bar to move it, drag the corner grip to resize.

You can also click the minimap button to open and close the config.

### Commands

`/mb` and `/missingbuffs` are the same. `/mb` on its own prints this list in game.

| Command | What it does |
| --- | --- |
| `/mb config` | Open or close the settings window and edit mode |
| `/mb unlock` / `/mb lock` | Open or close edit mode explicitly |
| `/mb add <buff name>` | Track a buff by name (names must match exactly; case doesn't matter) |
| `/mb remove <name>` | Stop tracking a buff |
| `/mb list` | List the tracked buffs |
| `/mb size <16-128>` | Set the icon size |
| `/mb sound` | Turn the sound alert on or off |
| `/mb text` | Turn the text alert on or off |
| `/mb minimap` | Hide or show the minimap button |
| `/mb welcome` | Turn the login message on or off |
| `/mb debug` | Open a window showing what the addon sees right now (useful in bug reports) |
| `/mb log` | After a fight, open a window with what the addon saw and did in combat |

## Combat limits

On this client, your own buffs are hidden from addons during combat, so the addon can't read them then.
Instead, in combat it uses what it can still see:

- Casting a tracked spell marks that buff active and restarts a timer (the duration is learned from the
  last time the buff was seen out of combat).
- When that timer runs out, the icon lights up.
- A buff that is cancelled, dispelled or applied by someone else mid-fight isn't noticed until combat ends,
  when everything is re-read.

`/mb log` (after a fight) shows what the addon saw and did in combat; `/mb debug` reports the current state.
Both open a window you can copy from.

## Files

| File | What it is |
| --- | --- |
| `MissingBuffs.toc` | Addon manifest: load order and saved variables |
| `main.lua` | The addon |
| `WeaponEnchantSpells.lua` | Generated list of weapon-enchant spells (see below) |
| `libs/LibCustomGlow-1.0` | Bundled library (MIT) that draws the game's own marching-ants glow |

## Regenerating `WeaponEnchantSpells.lua`

The list of weapon-enchant spells comes from the game's data tables, not from guesswork. After a client patch
that adds weapon enchants, rebuild it:

1. From wago.tools, download these tables as CSV for the new build: `SpellEffect`, `SpellItemEnchantment`,
   `SpellName` (`https://wago.tools/db2/<Table>/csv?build=<build>`).
2. Keep every spell whose effect type is `54` (enchant item temporarily) or `360` (the poison-style weapon
   enchant) **and** whose enchantment, via `EffectMiscValue_0`, has a duration greater than 0. That drops the
   permanent gear enchants.
3. Write the spell IDs into `ns.weaponEnchantSpells` and their lower-case names into `ns.weaponEnchantNames`.

## License

MIT, see `LICENSE`. The bundled library in `libs/LibCustomGlow-1.0` has its own MIT license in its folder.

## Credits

The marching-ants glow comes from LibCustomGlow (MIT license, copyright Benjamin Staneck, included in
`libs/LibCustomGlow-1.0/LICENSE`). It's a copy of the version bundled with other installed addons; see
`libs/LibCustomGlow-1.0/README.md` for its own documentation.
