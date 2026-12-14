# Visible Hotkeyed Shields for Oblivion Remastered

Version `1.0.0`

Visible Hotkeyed Shields is a standalone UE4SS Lua mod that displays the
most recently learned hotkeyed shield on the player's back when it is not being
used on the arm. It uses an inert cosmetic mesh actor and does not alter shield
stats, blocking, inventory records, or combat behavior.

It can be installed alongside Visible Hotkeyed Weapons, but neither mod requires
the other.

## Installation

Copy `VisibleHotkeyedShields` into:

```text
<game>/OblivionRemastered/Binaries/Win64/ue4ss/Mods
```

If required by your UE4SS setup, add this to `Mods/mods.txt`:

```text
VisibleHotkeyedShields : 1
```

## Placement

The mod uses the live arrow quiver's back socket when available and falls back
to `Quiver_Socket`. This uses the game's established quiver position instead of
a weapon endpoint or hand socket.

The shield uses two automatic placement profiles. With a quiver, bow, staff, or
back weapon present, it uses the original public-release clearance. When the
shield is the only object on the back, it moves inward for a more natural fit.

Edit `scripts/visible_hotkeyed_shields_config.lua` to tune either profile:

```lua
location = { X = -8, Y = 10, Z = 8 }, -- with back equipment
location = { X = -8, Y = 10, Z = 16 }, -- shield only
rotation = { Pitch = 0, Yaw = 0, Roll = -90 },
```

Socket axes can differ. If `X` does not move outward for the selected socket,
return it to zero and try the same adjustment on `Y` or `Z`.

Persisted shields restore automatically after the fade-to-game animation
finishes. Set `automaticRestore = false` in the configuration to require the
first confirmed movement, look, jump, draw, or quick-key input instead.

## Usage

Assign a shield to keyboard key `1`–`8` or a controller quick-key wheel slot,
then select it once. The mod learns that slot from the live shield actor.

- With a compatible one-handed weapon drawn, the game displays the real shield
  on the arm and the cosmetic back copy is hidden.
- With equipment sheathed, the live arm shield is hidden and its cosmetic copy
  appears on the back.
- With a bow, staff, or two-handed weapon equipped, the shield remains on the
  back because that weapon cannot use it on the arm.
- Unequipping a learned shield leaves its cosmetic copy on the back.

Learned slot metadata is stored at:

```text
Documents/My Games/Oblivion Remastered/Saved/VisibleHotkeyedShields.tsv
```

### Clearing learned shields

- Keyboard: press `0` to clear all learned shield slots.
- Controller: select the same learned slot three times within eight seconds to
  clear that slot.

## Known limitations

- A shield must be selected from its quick-key once before the mod can identify
  that slot as a shield.
- Placement can vary with shield mesh, armor, body shape, and animation.
- The direct quick-key icon mutation hooks are intentionally not used because
  they are unstable in the current game build; use the clearing controls above.

## Uninstallation

Remove `VisibleHotkeyedShields` from the UE4SS `Mods` directory. Optionally
delete `VisibleHotkeyedShields.tsv` from the game's Saved directory.
