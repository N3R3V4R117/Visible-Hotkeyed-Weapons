# Changelog

## Unreleased

- Track each learned weapon's TES form and reconcile it against the settled
  player inventory when a container closes. Transferred weapons now clear
  their learned body position and persistent cache record.
- Avoid hooking the inherited `SetInventory` array setter; UE4SS loses its
  native function-map entry when the container subclass invokes that hook and
  crashes in `ProcessInternal`.
- Keep reading older five-column cache files; newly written cache rows include
  the weapon form identity used by inventory ownership checks.

## 1.2.0 - 2026-08-24

- Rework load and world-transition restoration to avoid retaining weapon,
  mesh, actor, or component wrappers owned by the outgoing world.
- Restore automatically only after the fade back to gameplay completes, with
  confirmed movement, camera, jump, weapon-draw, and quick-key input as safe
  fallbacks. Remove early timer, apparent-world-stability, and controller-load
  paths that could run while streaming was still active.
- Reuse inert cosmetic actors instead of destroying and recreating them during
  weapon switching. Disable their collision and ticking to prevent movement
  interference and reduce UObject teardown churn.
- Store persistent cache entries as asset-path metadata and reacquire meshes
  only after a confirmed gameplay-ready signal.
- Fix completed saves resetting learned records before writing their new
  save-specific cache. Back weapons and staffs now persist with side weapons
  and bows across saves and autosaves.
- Improve restoration of two-handed weapons, staffs, bows, and sword scabbards,
  including packaged mappings for supported unique and Daedric staff meshes.

## 1.1.0 - 2026-08-22

- Isolate persistent weapon-display caches by both character name and save
  slot.
- Add a native UE4SS identity helper that reads save-slot metadata directly and
  passes only a sanitized plain-text event to Lua, avoiding the unstable Lua
  `FString` parameter conversion path.
- Keep character-only caching as a fallback when the native identity bridge is
  unavailable.
- Clear and detach the previous character's learned displays when a new game is
  confirmed, keeping restoration suppressed until the new character is named.
- Migrate the old shared cache once to the first loaded existing character.

## 1.0.1 - 2026-08-18

- Defer cache reacquisition and cosmetic actor spawning when a weapon-change
  event observes invalidated assets during world travel, preventing actors from
  being spawned into an outgoing or transitional world.
- Suspend weapon-event refreshes during travel and restore only after the world,
  player, and body mesh identities remain stable.
- Reject worlds exposed as tearing down; use engine readiness flags for a fast
  three-sample recovery when available, with a four-second identity-stability
  fallback for this game's reused-world transitions.
- Avoid rebuilding displays on every scheduled restore retry.

## 1.0.0 - 2026-08-17

- First public release.
- Document the tested keyboard/controller workflow, clearing controls, install
  layout, persistence, and current limitations.
- Keep inventory-preview rendering and shields out of the initial release.

- Resolve generic and named staffs from their packaged assets, using static or
  skeletal display actors according to each staff's actual mesh type.
- Limit added weapon visuals to one per side, back, and bow body position.
- Replace each position with the most recently learned hotkey-wheel weapon.
- Keep wheel mutation hooks disabled because hooking the Blueprint UI events can
  recurse during startup and cause a game-thread stack overflow.
- Destroy superseded inert display actors instead of leaving hidden actors behind.
- Delay spawned-actor component discovery and use the player's body mesh for attachment.
- Reject UE4SS null component wrappers by probing the type-specific mesh getter,
  and only mark a display ready after mesh assignment succeeds.
- Use UE5's reflected `SetSkeletalMeshAsset` API and try every component access
  route before rejecting a spawned display actor.
- Refresh display visibility after every controller selection, even when the
  selected weapon's live component cannot be learned during the swap.
- Snap display location and rotation to the body socket instead of preserving
  the actor's pre-attachment world transform as a socket-relative offset.
- Resolve generic static/skeletal actor components through their native getter
  before falling back to UE4SS root and property wrappers.
- Persist one selected weapon for each side/back/bow position and restore those
  three cached positions once when the player character loads.
- Store the cache in Oblivion's user-writable `Saved` folder instead of relying
  on UE4SS's process-relative mod directory.
- Load cached asset wrappers once per process and restore once after gameplay
  pawn possession, avoiding repeated asset loads and actor churn.
- Do not call through old display wrappers during world/pawn replacement; the
  outgoing world owns those actors and tears them down safely.
- Load cached assets lazily after the gameplay/load event instead of during
  UE4SS startup before Unreal's asset system is ready.
- Handle the dedicated Continue action and post-seamless-travel callback so
  cached displays are restored after the gameplay world replaces the menu world.
- Identify pawns by UObject address instead of reusable full names, and discard
  stale display records after settled load/travel events.
- Reacquire cached assets only when their UObject wrappers become invalid across
  a world transition, rather than repeatedly loading valid assets.
- Classify `VWeapon_Staff` actors as back weapons even when their sheath socket
  is unavailable during capture.
- Show one equipped shield on its sheath/back socket while weapons are sheathed,
  and hide the duplicate while the game is actively using the shield.
- Disable the shield extension while core weapon support is being completed.
- Capture fully constructed weapons through `VPairedPawn:OnWeaponChanged`, which
  provides a more reliable staff capture point than quick-key timing alone.
- Enumerate Blueprint-added mesh components when inherited/root components do
  not expose a mesh, as with `BP_GoblinShaman_Staff`.
- Add a read-only, once-per-actor staff component diagnostic for Blueprint
  layouts that still expose no usable mesh.
- Resolve the Goblin Shaman staff's packaged skeletal mesh directly because its
  runtime weapon actor exposes an empty static-mesh root.
- Locate an already loaded staff skeletal mesh by object name when the hashed
  IO Store container does not expose its full package directory.
- Reject null-UObject component wrappers before invoking mesh getters, so an
  empty staff component cannot abort quick-key handling or bow refreshes.
- Bypass the Goblin Shaman staff's racy null component completely and resolve
  its skeletal mesh before generic weapon-component inspection.
- Fix the loaded-asset helper's Lua declaration order so it captures the local
  safety functions instead of calling an undefined global during staff hooks.
- Give staffs an independent persisted body position on `Staff_Socket`, allowing
  one staff and one two-handed back weapon to be displayed simultaneously.
- Migrate older cached staff rows from `back` to the new `staff` position.
- Read the quick-key view model's final icon array when the wheel closes and
  clear learned slots whose icons are empty.
- Remove the matching persisted position when a hotkey slot is cleared, rather
  than allowing its stale cache record to recreate the display.
- Snapshot controller quick-key icons during selection because the controller
  wheel does not invoke the view model's close event in this game build.
- Do not learn the unchanged equipped weapon into an empty quick-key slot on the
  final delayed controller capture attempt.
- Do not treat a hotkey toggling its equipped weapon off as slot removal; an
  empty equipped-weapon state means the still-hotkeyed weapon should show.
- Capture the modern wheel's native full `UpdateIcons` array and reconcile empty
  slots once when the player inventory closes.
- Reverted the `UpdateIcons` and inventory-close hooks after they caused a boot
  crash in the current game/UE4SS build.
- Add an `F9` read-only probe for favorited inventory items and their TES forms,
  avoiding all menu and modern-wheel hook registration.
- Also run the probe from proven Moonlight-compatible number-key input while
  preserving the existing hotkey capture behavior.
- Expand the bounded inventory probe with status flags, type, equipped state,
  inventory index, and TES form after the generic favorite flag proved unused.
- Log inventory view-model identity, array length, and TArray iteration errors
  instead of suppressing an empty probe result.
- Iterate `GetInventory()` as a native Lua table in this UE4SS build, with a
  TArray fallback for compatibility.
- Manually reflect relevant properties from live legacy/modern quick-key widget
  objects while inventory is open, without registering menu hooks.
- Read `VQuickKeysMenuViewModel:GetIcons()` as a native Lua table in this build,
  allowing the existing safe controller-selection event to identify empty slots.
- Disable icon-based removal after testing showed the view model can retain stale
  assignments that do not match the actual hotkey wheel.
- Add keyboard `0` to safely clear every remembered body weapon and empty the
  persistent mod cache; remaining hotkeys can then be selected once to rebuild.
- Remove temporary inventory-probe input triggers from normal gameplay.
- Add controller clearing: select the same wheel slot three times within eight
  seconds to target its body position.
- Make controller triple-select clear the entire associated body position and
  discard its older learned fallbacks, while leaving other positions untouched.
- Debounce bursts of `OnWeaponChanged` during world transitions into one delayed
  refresh, preventing dozens of queued game-thread callbacks from stalling load.
- Cancel pending controller learning when a body position is manually cleared,
  so a delayed weapon event cannot immediately recreate it.
- Reacquire invalid cached assets during normal refresh when interior/exterior
  travel reuses the same pawn and bypasses creation/possession restore hooks.
- Make generic static-mesh components movable before assigning sword and
  scabbard meshes at runtime.
- Capture and persist blade scabbard meshes, including enriching an existing
  cached sword record when its scabbard becomes available later.

- Uses nonzero UObject addresses to reject UE4SS null wrappers.
- Retrieves generic display actors' real mesh component through their root component.
- Uses four bounded post-controller-selection snapshots and accepts the first changed weapon.

## 0.3.4-dev

- Replaced the unused radial-menu close event with a 1.5-second stable-selection
  generation timer.
- Ignores transient controller slots encountered while moving around the wheel.

## 0.3.3-dev

- Captures controller selections after the radial menu closes and equip completes.
- Replaced unsupported dynamic components with generic inert engine mesh actors.
- Uses `AStaticMeshActor` for melee/scabbard visuals and `ASkeletalMeshActor` for bows.
- Generic display actors have collision and ticking disabled.

## 0.3.2-dev

- Hooked `RegisterSendSelectedQuickKey` for controller and radial-menu selection.
- Routed keyboard and controller input through one debounced capture path.
- Preserved the no-polling lifecycle.

## 0.3.1-dev

- Removed custom arrow and quiver handling; vanilla equipped quivers remain visible.
- Replaced invalid raw component construction with `AddComponentByClass`.
- Re-fetches the player pawn immediately before component creation.
- Added one-second key-repeat debouncing per slot.

## 0.3.0-dev

- Added before/after hotkey state comparison to distinguish weapons from quivers.
- Added inert static/skeletal mesh component creation on the player pawn.
- Added side, back, and quiver socket attachment with collision disabled.
- Added active-item duplicate hiding and per-pawn component reset.

## 0.2.1-dev

- Replaced unsafe menu polling with event-driven bindings for vanilla slots 1–8.
- Added delayed, game-thread capture of weapon, scabbard, bow, and quiver meshes.
- Re-fetches all Unreal objects inside each callback and retains only mesh assets.
- Does not create actors or components.

## 0.2.0-dev

- Added a read-only reflection probe for the current-patch quick-key menu view
  model and its `GetQuickKeys` array.
- Added filtered property discovery for slot, item, FormID, icon, and key fields.
- Increased the polling interval to one second while performing reflection.

## 0.1.1-dev

- Disabled live `VWeapon` actor spawning after an in-game test showed that cloned
  weapon blueprints execute gameplay initialization.
- Fixed UE4SS identity tracking to compare stable Unreal names instead of transient
  Lua wrapper objects, preventing an unbounded spawn/rebuild loop.

## 0.1-dev

- Added a UE4SS Lua discovery prototype.
- Added runtime weapon-class learning and display-actor attachment.
- Added conservative error handling, logging, configuration, and test notes.
