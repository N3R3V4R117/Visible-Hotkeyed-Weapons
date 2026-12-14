# Visible Hotkeyed Weapons for Oblivion Remastered

Version `1.2.0`

## Source code

- `src/VisibleHotkeyedWeapons/` contains the weapon mod's Lua scripts and
  configuration. `scripts/main.lua` is the active entry point; the other
  diagnostic and alternate entry scripts are retained for development.
- `native/VisibleHotkeyedWeaponsIdentity/` contains the C++ UE4SS identity
  helper and its CMake and xmake build definitions. Build it within a compatible
  UE4SS C++ mod development environment; the build definitions depend on UE4SS
  targets and rules and are not standalone builds. The CMake target requires
  C++23.
- `src/VisibleHotkeyedShields/` contains the separate shield companion mod,
  with its own README and configuration.

This repository contains the current development source, including the changes
listed under **Unreleased** in `CHANGELOG.md`. Generated packages, compiled
binaries, local research checkouts, and extracted game metadata are excluded.

Visible Hotkeyed Weapons keeps learned hotkeyed weapons visible on the player
character while they are not equipped. It uses inert cosmetic mesh actors and
does not clone live weapon actors or modify weapon gameplay behavior.

## Features

- Keyboard and controller hotkey support.
- One visible weapon in each supported body position:
  - one-handed weapon on the side;
  - two-handed weapon on the back;
  - staff on the staff socket;
  - bow on the bow socket.
- Displays sword scabbards when the weapon provides one.
- Replaces the previous weapon when a newer weapon is learned for the same body
  position, preventing multiple weapons from overlapping on one socket.
- Hides the cosmetic copy while that weapon is equipped and lets the game render
  the equipped weapon normally.
- Remembers learned weapon paths independently for each character and save
  slot. After loading or changing worlds, safely rebuilds displays when the
  fade back to gameplay completes. The first movement, look, jump, weapon-draw,
  or quick-key input provides a fallback. Starting a new game begins with no
  learned displays.
- Leaves the equipped quiver to the base game.

## Requirements

- Oblivion Remastered on Windows.
- A game-compatible UE4SS installation with Lua mod support.

OBSE64 is not required.

## Installation

Extract the archive into:

```text
<game>/OblivionRemastered/Binaries/Win64/ue4ss/Mods
```

The installed files should be located at:

```text
ue4ss/Mods/VisibleHotkeyedWeapons/scripts/main.lua
ue4ss/Mods/VisibleHotkeyedWeaponsIdentity/dlls/main.dll
```

If your UE4SS setup requires explicit mod entries, add this line to
`ue4ss/Mods/mods.txt`:

```text
VisibleHotkeyedWeapons : 1
VisibleHotkeyedWeaponsIdentity : 1
```

Restart the game after installing or updating the mod.

## Usage

Assign a weapon to a keyboard hotkey or controller wheel slot, then select it
once. The mod learns its body position when the game equips it. Switch to a
different item and the learned weapon remains visible on the character.

After loading a save or changing worlds, the mod waits until the fade back to
gameplay finishes before restoring cached weapons. If that event is unavailable,
the first movement, camera-look, jump, weapon-draw, or quick-key input triggers
the restore. Missing cached meshes are loaded only after one of these confirmed
gameplay-ready signals; the mod never rebuilds displays during world teardown.

The most recently learned weapon replaces an older weapon using the same body
position.

### Clearing displays

- Keyboard: press `0` to clear all remembered body weapons.
- Controller: select the same wheel slot three times within eight seconds to
  clear that weapon's body position. This clears only that position and does not
  fall back to an older weapon.

Each character/save cache is stored at:

```text
Documents/My Games/Oblivion Remastered/Saved/VisibleHotkeyedWeapons_<character>__<save-slot>.tsv
```

The native identity helper writes its latest event to
`VisibleHotkeyedWeapons.bridge` in the same directory. It contains no gameplay
data and may be deleted while the game is closed. Older character-only caches
remain supported as a fallback and initialize a save-specific cache when first
loaded.

## Known limitations

- The mod learns a hotkeyed weapon when the slot is selected; it cannot safely
  read every native wheel assignment directly in the current game/UE4SS build.
- Some uncommon or mod-added staffs may not display until their mesh is mapped.
- Shields are not included in version 1.0.0.
- Extra weapons are not mirrored onto the separate character preview used by
  the inventory menu.
- Cosmetic placement uses the character's existing sockets, so clipping can
  vary with armor, body shape, animation, or weapon mesh.

## Uninstallation

Remove the `VisibleHotkeyedWeapons` and `VisibleHotkeyedWeaponsIdentity`
directories from `ue4ss/Mods`. You may also
delete the `VisibleHotkeyedWeapons_*.tsv` files from the Saved directory to
remove the per-character/save caches.
