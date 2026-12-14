local UEHelpers = require("UEHelpers")

local TAG = "[VisibleHotkeyedWeapons:Display]"
local slots = {}
local displays = {}
local ownerKey = nil
local ownerWorldKey = nil
local lastPress = {}
local pendingControllerSlot = nil
local controllerGeneration = 0
local learnSequence = 0
local slotIcons = {}
local lastIconSnapshot = nil
local inventoryWheelPresence = {}
local inventoryWheelSnapshotValid = false
local inventoryReconcileGeneration = 0
local controllerClearSlot = nil
local controllerClearCount = 0
local controllerClearStartedAt = 0
local weaponEventGeneration = 0
local ENABLE_WHEEL_MUTATION_HOOKS = false -- Blueprint UI hooks recurse during startup in this build.
-- Diagnostic phases: 1 observes cache/load timing only; 2 also performs
-- non-loading cached mesh lookups. Neither phase creates cosmetic actors.
local DIAGNOSTIC_PHASE = 7
local SUPPRESS_CACHE_WRITES = false
local ALLOW_POST_LOAD_ASSET_LOADING = true
local VERBOSE_DIAGNOSTICS = false
local diagnosticSpawned = false
local USE_LOADING_SCREEN_COMPLETION = true
local ENABLE_AUTOMATIC_COMPLETION_RESTORE = false
local controlProbeGeneration = 0
local userProfile = os.getenv("USERPROFILE") or "."
local CACHE_DIRECTORY = userProfile
    .. "\\Documents\\My Games\\Oblivion Remastered\\Saved"
local LEGACY_CACHE_PATH = CACHE_DIRECTORY .. "\\VisibleHotkeyedWeapons.tsv"
local BRIDGE_PATH = CACHE_DIRECTORY .. "\\VisibleHotkeyedWeapons.bridge"
local activeCharacterKey = nil
local activeSaveKey = nil
local cachePath = nil
-- Persistent cache entries are path-only metadata. Never retain or eagerly
-- recreate Unreal asset wrappers across a load; the game will expose a fresh
-- mesh when the player next selects that weapon.
local cachedRecords = {}
local newGamePending = false
local cacheLoaded = false
local ENABLE_SHIELD_DISPLAY = false
local staffDiagnosticActor = nil
local staffMeshCache = {}
local scheduleCachedRestore
local startControlReadinessProbe
local transitionSuspended = false
local transitionOriginWorldKey = nil
local movementRestoreQueued = false

local function log(message)
    print(string.format("%s %s\n", TAG, message))
end

local function safe(label, callback)
    local ok, result = pcall(callback)
    if not ok then log(string.format("%s failed: %s", label, tostring(result))) end
    return ok and result or nil
end

local function quiet(callback)
    local ok, result = pcall(callback)
    return ok and result or nil
end

local function valid(object)
    if object == nil then return false end
    local address = quiet(function() return object:GetAddress() end)
    if address ~= nil and address == 0 then return false end
    return quiet(function() return object:IsValid() end) == true
end

local function nameOf(object)
    if not valid(object) then return "<none>" end
    return safe("GetFullName", function() return object:GetFullName() end) or tostring(object)
end

local function textOf(value)
    if value == nil then return nil end
    if type(value) == "string" then return value end
    return quiet(function() return value:ToString() end) or tostring(value)
end

local function characterFileKey(name)
    local key = string.lower(tostring(name or ""))
    key = string.gsub(key, "^%s+", "")
    key = string.gsub(key, "%s+$", "")
    if key == "" or key == "<none>" then return nil end
    key = string.gsub(key, "[^%w%._%-]", "_")
    return key
end

local function cachePathFor(characterKey, saveKey)
    local suffix = saveKey and ("__" .. saveKey) or ""
    return CACHE_DIRECTORY .. "\\VisibleHotkeyedWeapons_" .. characterKey .. suffix .. ".tsv"
end

local function activateCharacter(name, source, force)
    local key = characterFileKey(name)
    if not key then return false end
    if key == activeCharacterKey and not force then
        newGamePending = false
        return true
    end
    activeCharacterKey = key
    cachePath = cachePathFor(key, activeSaveKey)
    if source == "last loaded save" then
        local existing = io.open(cachePath, "r")
        if existing then
            existing:close()
        else
            -- Upgrade the old character cache into the first save-specific
            -- cache selected for that character. Keep the source intact so a
            -- second save can be initialized independently if desired.
            local characterLegacyPath = cachePathFor(key, nil)
            local legacy = activeSaveKey and io.open(characterLegacyPath, "r")
                or io.open(LEGACY_CACHE_PATH, "r")
            if legacy then
                local contents = legacy:read("*a")
                legacy:close()
                local migrated = io.open(cachePath, "w")
                if migrated then
                    migrated:write(contents)
                    migrated:close()
                    if not activeSaveKey then
                        os.rename(LEGACY_CACHE_PATH, LEGACY_CACHE_PATH .. ".migrated")
                    end
                    log("initialized the selected save from its legacy character cache")
                end
            end
        end
    end
    newGamePending = false
    cacheLoaded = false
    slots = {}
    cachedRecords = {}
    displays = {}
    ownerKey = nil
    ownerWorldKey = nil
    log(string.format("activated cache character='%s' save='%s' from %s",
        key, tostring(activeSaveKey or "character fallback"), tostring(source)))
    return true
end

local function resolveLoadedCharacter()
    if newGamePending then return false end
    local subsystems = quiet(function() return FindAllOf("VAltarUISubsystem") end) or {}
    for _, subsystem in ipairs(subsystems) do
        if valid(subsystem) then
            local playerName = quiet(function()
                return subsystem:GetPlayerNameTextFromLastLoadedSave()
            end)
            if activateCharacter(textOf(playerName), "last loaded save") then return true end
        end
    end
    return activeCharacterKey ~= nil
end

-- This must be declared after quiet/valid/nameOf. Lua only captures locals that
-- are already in lexical scope at function declaration time.
local function findLoadedAssetByName(className, assetName)
    local objects = quiet(function() return FindAllOf(className) end)
    if objects == nil then return nil end
    for _, object in ipairs(objects) do
        if valid(object) then
            local fullName = nameOf(object)
            if string.find(fullName, assetName, 1, true) then
                log("found loaded " .. className .. " by name: " .. fullName)
                return object
            end
        end
    end
    return nil
end

local function meshFromComponent(component, kind)
    -- UE4SS can return a non-nil Lua wrapper whose underlying UObject address
    -- is null. Calling any reflected method on that wrapper aborts the hook.
    if not valid(component) then return nil end
    if kind == "skeletal" then
        return quiet(function() return component:GetSkeletalMeshAsset() end)
            or quiet(function() return component.SkeletalMesh end)
    end
    return quiet(function() return component:GetStaticMesh() end)
        or quiet(function() return component.StaticMesh end)
end

local function configureMeshComponent(actor, kind, mesh)
    if not valid(actor) then return nil end
    local candidates = {}
    local function add(candidate)
        if candidate ~= nil then candidates[#candidates + 1] = candidate end
    end
    add(quiet(function()
        if kind == "skeletal" then return actor:GetSkeletalMeshComponent() end
        return actor:GetStaticMeshComponent()
    end))
    add(quiet(function() return actor:K2_GetRootComponent() end))
    add(quiet(function()
        if kind == "skeletal" then return actor.SkeletalMeshComponent end
        return actor.StaticMeshComponent
    end))
    local componentClass = quiet(function()
        return StaticFindObject(kind == "skeletal"
            and "/Script/Engine.SkeletalMeshComponent"
            or "/Script/Engine.StaticMeshComponent")
    end)
    if valid(componentClass) then
        add(quiet(function()
            return actor:GetComponentByClass(componentClass)
        end))
    end
    for _, component in ipairs(candidates) do
        if valid(component) then
            local assigned = false
            if kind == "skeletal" then
                assigned = pcall(function() component:SetSkeletalMeshAsset(mesh) end)
                if not assigned then
                    assigned = pcall(function() component:SetSkeletalMesh(mesh, false) end)
                end
                if not assigned then
                    assigned = pcall(function() component.SkeletalMesh = mesh end)
                end
            else
                pcall(function() component:SetMobility(2) end) -- Movable; required for runtime mesh changes.
                assigned = pcall(function() component:SetStaticMesh(mesh) end)
                if not assigned then
                    assigned = pcall(function() component.StaticMesh = mesh end)
                end
            end
            if assigned then
                local observed = meshFromComponent(component, kind)
                if valid(observed) and nameOf(observed) == nameOf(mesh) then
                    return component
                end
            end
        end
    end
    return nil
end

local function meshFromActorComponents(actor, kind)
    if not valid(actor) then return nil end
    local componentClass = quiet(function()
        return StaticFindObject(kind == "skeletal"
            and "/Script/Engine.SkeletalMeshComponent"
            or "/Script/Engine.StaticMeshComponent")
    end)
    if not valid(componentClass) then return nil end
    local components = quiet(function() return actor:GetComponentsByClass(componentClass) end)
    if components == nil then return nil end
    local foundMesh, foundComponent
    pcall(function()
        components:ForEach(function(_, element)
            if foundMesh then return end
            local component = quiet(function() return element:get() end) or element
            local mesh = meshFromComponent(component, kind)
            if valid(mesh) then
                foundMesh = mesh
                foundComponent = component
            end
        end)
    end)
    if valid(foundMesh) then
        log(string.format("found %s mesh on child component %s: %s",
            kind, nameOf(foundComponent), nameOf(foundMesh)))
    end
    return foundMesh
end

local function diagnoseStaffActor(actor)
    if not valid(actor) then return end
    local actorKey = tostring(quiet(function() return actor:GetAddress() end) or nameOf(actor))
    if staffDiagnosticActor == actorKey then return end
    staffDiagnosticActor = actorKey
    log("staff diagnostic actor=" .. nameOf(actor))
    local root = quiet(function() return actor:K2_GetRootComponent() end)
    log("staff diagnostic root=" .. nameOf(root)
        .. " staticMesh=" .. nameOf(meshFromComponent(root, "static"))
        .. " skeletalMesh=" .. nameOf(meshFromComponent(root, "skeletal")))
    local main = quiet(function() return actor.MainStaticMeshComponent end)
    log("staff diagnostic MainStaticMeshComponent=" .. nameOf(main)
        .. " mesh=" .. nameOf(meshFromComponent(main, "static")))
    local actorComponentClass = quiet(function()
        return StaticFindObject("/Script/Engine.ActorComponent")
    end)
    local components = valid(actorComponentClass)
        and quiet(function() return actor:GetComponentsByClass(actorComponentClass) end) or nil
    if components ~= nil then
        pcall(function()
            components:ForEach(function(_, element)
                local component = quiet(function() return element:get() end) or element
                log("staff diagnostic component=" .. nameOf(component)
                    .. " staticMesh=" .. nameOf(meshFromComponent(component, "static"))
                    .. " skeletalMesh=" .. nameOf(meshFromComponent(component, "skeletal")))
            end)
        end)
    end
end

local STAFF_MESH_RULES = {
    -- Specific names must precede the generic Staff01/02/03 rules.
    { needle = "goblinshaman",          asset = "SK_GoblinShaman_Staff",       kind = "skeletal" },
    { needle = "everscamp",             asset = "SM_Everscamp_Staff",          kind = "static" },
    { needle = "grummiteobeliskpriest", asset = "SM_GrummiteObeliskPriest_Staff", kind = "static" },
    { needle = "grummiteobelisk",       asset = "SM_GrummiteObelisk_Staff",    kind = "static" },
    { needle = "hrormir",               asset = "SM_HrormirsIce_Staff",        kind = "static" },
    { needle = "indarys",               asset = "SM_Indarys_Staff",            kind = "static" },
    { needle = "kingofworms",           asset = "SM_KingOfWorms_Staff",        kind = "static" },
    { needle = "screamingbranch",       asset = "SM_SE11ScreamingBranch",      kind = "static" },
    { needle = "sanguine",              asset = "SM_SanguineRose_Staff",       kind = "static" },
    { needle = "sheogorath",            asset = "SM_Sheogorath_Staff",         kind = "static" },
    { needle = "skullofcorruption",     asset = "SM_SkullOfCorruption_Staff",  kind = "static" },
    { needle = "wabbajack",             asset = "SM_Wabbajack_Staff",          kind = "static" },
    { needle = "staff01",               asset = "SM_Staff01",                  kind = "static" },
    { needle = "staff02",               asset = "SM_Staff02",                  kind = "static" },
    { needle = "staff03",               asset = "SM_Staff03",                  kind = "static" },
}

local function resolveKnownStaffMesh(weaponType)
    local typeKey = string.lower(tostring(weaponType or ""))
    for _, rule in ipairs(STAFF_MESH_RULES) do
        if string.find(typeKey, rule.needle, 1, true) then
            if valid(staffMeshCache[rule.asset]) then
                return staffMeshCache[rule.asset], rule.kind
            end
            local path = "/Game/Art/Equipment/staffs/" .. rule.asset .. "." .. rule.asset
            local mesh = quiet(function() return LoadAsset(path) end)
            if not valid(mesh) then
                local className = rule.kind == "skeletal" and "SkeletalMesh" or "StaticMesh"
                mesh = findLoadedAssetByName(className, rule.asset)
            end
            if valid(mesh) then
                staffMeshCache[rule.asset] = mesh
                log("resolved staff mesh kind=" .. rule.kind .. " asset=" .. nameOf(mesh))
                return mesh, rule.kind
            end
            log("could not resolve staff mesh path=" .. path)
            return nil, nil
        end
    end
    log("no packaged staff mesh rule for " .. tostring(weaponType))
    return nil, nil
end

local function getPlayer()
    local controller = safe("player controller", function() return UEHelpers:GetPlayerController() end)
    local pawn = valid(controller) and safe("player pawn", function() return controller.Pawn end) or nil
    return valid(pawn) and pawn or nil
end

local function getState()
    local pawn = getPlayer()
    if not pawn then return nil end
    local world = quiet(function() return pawn:GetWorld() end)
    local pairing = safe("pairing component", function() return pawn.WeaponsPairingComponent end)
    if not valid(pairing) then return nil end

    local weapon = safe("equipped weapon", function() return pairing:GetEquippedWeaponActor() end)
    local weaponForm = safe("equipped weapon form", function()
        return pairing:GetEquippedWeaponForm()
    end)
    local weaponType = valid(weapon) and quiet(function() return weapon:GetClass():GetFullName() end) or nil
    local isStaff = string.find(string.lower(tostring(weaponType or "")), "staff", 1, true) ~= nil
    local staticComp = valid(weapon) and not isStaff and quiet(function()
        return weapon.MainStaticMeshComponent
    end) or nil
    local skeletalComp = valid(weapon) and not isStaff and quiet(function()
        return weapon.MainSkeletalMeshComponent
    end) or nil
    local scabbardComp = valid(weapon) and not isStaff and quiet(function()
        return weapon.ScabbardMeshComponent
    end) or nil
    local shield = ENABLE_SHIELD_DISPLAY
        and safe("equipped shield", function() return pairing:GetEquippedShieldActor() end) or nil
    local shieldComp = valid(shield) and quiet(function()
        return shield.MainStaticMeshComponent
    end) or nil

    local weaponMesh, kind
    if isStaff then
        weaponMesh, kind = resolveKnownStaffMesh(weaponType)
    end
    if not isStaff then
        weaponMesh = meshFromComponent(staticComp, "static")
        if valid(weaponMesh) then
            kind = "static"
        else
            weaponMesh = meshFromComponent(skeletalComp, "skeletal")
            if valid(weaponMesh) then kind = "skeletal" end
        end
    end
    if not valid(weaponMesh) and valid(weapon) and not isStaff then
        local root = quiet(function() return weapon:K2_GetRootComponent() end)
        weaponMesh = meshFromComponent(root, "static")
        if valid(weaponMesh) then
            kind = "static"
        else
            weaponMesh = meshFromComponent(root, "skeletal")
            if valid(weaponMesh) then kind = "skeletal" end
        end
    end
    if not valid(weaponMesh) and valid(weapon) and not isStaff then
        weaponMesh = meshFromActorComponents(weapon, "static")
        if valid(weaponMesh) then
            kind = "static"
        else
            weaponMesh = meshFromActorComponents(weapon, "skeletal")
            if valid(weaponMesh) then kind = "skeletal" end
        end
    end
    return {
        pawn = pawn,
        pawnKey = tostring(quiet(function() return pawn:GetAddress() end) or nameOf(pawn)),
        worldKey = valid(world)
            and tostring(quiet(function() return world:GetAddress() end) or nameOf(world)) or nil,
        weaponMesh = weaponMesh,
        weaponKey = nameOf(weaponMesh),
        weaponKind = kind,
        weaponType = weaponType,
        weaponFormKey = nameOf(weaponForm),
        weaponSocket = valid(weapon) and safe("sheathed socket", function()
            return weapon:GetSheathedAttachmentSocketName():ToString()
        end) or nil,
        scabbardMesh = meshFromComponent(scabbardComp, "static"),
        shieldMesh = meshFromComponent(shieldComp, "static"),
        shieldSocket = valid(shield) and quiet(function()
            return shield:GetSheathedAttachmentSocketName():ToString()
        end) or nil,
        weaponDrawn = quiet(function() return pairing:IsWeaponDrawn() end) == true,
    }
end

local function setVisible(display, visible)
    if display then display.desiredVisible = visible end
    -- Display wrappers are only retained for their owning world and are dropped
    -- before transition callbacks can touch them. Avoid IsValid() on retained
    -- wrappers: UE4SS can itself access freed UObject metadata while probing a
    -- stale wrapper.
    if display and display.ready and display.actor ~= nil then
        safe("actor visibility", function() display.actor:SetActorHiddenInGame(not visible) end)
    end
end

local function destroyDisplay(key)
    local display = displays[key]
    -- Do not destroy cosmetic actors during gameplay. Rapid weapon events can
    -- overlap actor teardown and leave UE4SS wrappers pointing at freed memory.
    -- Keep at most one inert actor per display role, hide it, and reuse it.
    setVisible(display, false)
end

local function weaponPosition(entry)
    if not entry then return nil end
    if entry.position then return entry.position end
    local socket = string.lower(tostring(entry.socket or ""))
    local typeKey = string.lower(tostring(entry.typeKey or ""))
    if string.find(typeKey, "staff", 1, true)
        or string.find(socket, "staff", 1, true) then return "staff" end
    if entry.kind == "skeletal" or string.find(socket, "bow", 1, true) then
        return "bow"
    end
    if string.find(socket, "side", 1, true) then return "side" end
    return "back"
end

local function assetPath(fullName)
    if not fullName or fullName == "<none>" then return nil end
    return string.match(fullName, "^%S+%s+(.+)$") or fullName
end

local function newestWeaponsByPosition()
    local newest = {}
    for _, slotEntry in pairs(slots) do
        local weapon = slotEntry.weapon
        local position = weaponPosition(weapon)
        if position and valid(weapon.mesh) then
            local previous = newest[position]
            if not previous or (weapon.sequence or 0) > (previous.sequence or 0) then
                newest[position] = weapon
            end
        end
    end
    return newest
end

local function saveCache()
    if SUPPRESS_CACHE_WRITES then
        log("diagnostic phase suppressed persistent cache write")
        return
    end
    if not cachePath and not resolveLoadedCharacter() then
        log("deferred cache save until a character identity is available")
        return
    end
    local file = io.open(cachePath, "w")
    if not file then
        log("could not open persistent weapon cache for writing")
        return
    end
    local records = {}
    for position, record in pairs(cachedRecords) do
        records[position] = record
    end
    for position, weapon in pairs(newestWeaponsByPosition()) do
        records[position] = {
            kind = weapon.kind or "static",
            socket = weapon.socket or "None",
            meshPath = assetPath(weapon.key) or "<none>",
            scabbardPath = assetPath(nameOf(weapon.scabbardMesh)) or "<none>",
            formKey = weapon.formKey or "<none>",
        }
    end
    for position, record in pairs(records) do
        file:write(table.concat({
            position,
            record.kind or "static",
            record.socket or "None",
            record.meshPath or "<none>",
            record.scabbardPath or "<none>",
            record.formKey or "<none>",
        }, "\t"), "\n")
    end
    file:close()
    log(string.format("saved persistent body-position cache to %s", cachePath))
end

local function loadCache()
    if not resolveLoadedCharacter() or not cachePath then return 0 end
    local file = io.open(cachePath, "r")
    if not file then return 0 end
    cachedRecords = {}
    local loaded = 0
    for line in file:lines() do
        local position, kind, socket, meshPath, scabbardPath, formKey =
            string.match(line, "^([^\t]+)\t([^\t]+)\t([^\t]+)\t([^\t]+)\t([^\t]+)\t([^\t]+)$")
        if not position then
            position, kind, socket, meshPath, scabbardPath =
                string.match(line, "^([^\t]+)\t([^\t]+)\t([^\t]+)\t([^\t]+)\t([^\t]+)$")
        end
        if position and meshPath and meshPath ~= "<none>" then
            -- Migrate caches created before staffs had an independent body
            -- position. The staff socket is unambiguous even without typeKey.
            if position == "back"
                and string.find(string.lower(tostring(socket or "")), "staff", 1, true) then
                position = "staff"
            end
            cachedRecords[position] = {
                kind = kind,
                socket = socket,
                meshPath = meshPath,
                scabbardPath = scabbardPath,
                formKey = formKey,
            }
            loaded = loaded + 1
            log(string.format("remembered cached %s weapon path; waiting for game-loaded mesh: %s",
                position, meshPath))
        end
    end
    file:close()
    return loaded
end

local function cachedAssetsInvalid()
    -- Cached records no longer contain UObjects, so there is nothing here that
    -- can become stale during world teardown.
    return false
end

local function restoreLoadedCachedWeapons(loadMissingAssets)
    local restored = 0
    for position, record in pairs(cachedRecords) do
        if VERBOSE_DIAGNOSTICS then
            log(string.format("diagnostic lookup begin position=%s path=%s",
                tostring(position), tostring(record.meshPath)))
        end
        local mesh = record.meshPath and record.meshPath ~= "<none>"
            and quiet(function() return StaticFindObject(record.meshPath) end) or nil
        if not valid(mesh) and loadMissingAssets
            and record.meshPath and record.meshPath ~= "<none>" then
            log(string.format("loading missing cached %s mesh after gameplay confirmation: %s",
                tostring(position), tostring(record.meshPath)))
            mesh = quiet(function() return LoadAsset(record.meshPath) end)
        end
        if VERBOSE_DIAGNOSTICS then
            log(string.format("diagnostic lookup returned position=%s nonnil=%s",
                tostring(position), tostring(mesh ~= nil)))
        end
        if valid(mesh) then
            local scabbard = record.scabbardPath and record.scabbardPath ~= "<none>"
                and quiet(function() return StaticFindObject(record.scabbardPath) end) or nil
            if not valid(scabbard) and loadMissingAssets
                and record.scabbardPath and record.scabbardPath ~= "<none>" then
                scabbard = quiet(function() return LoadAsset(record.scabbardPath) end)
            end
            slots["cache_" .. position] = { weapon = {
                mesh = mesh,
                key = nameOf(mesh),
                kind = record.kind,
                socket = record.socket,
                position = position,
                scabbardMesh = valid(scabbard) and scabbard or nil,
                formKey = record.formKey,
                sequence = 0,
            } }
            restored = restored + 1
        end
    end
    return restored
end

local function spawnDiagnosticActors(state)
    if DIAGNOSTIC_PHASE < 3 or DIAGNOSTIC_PHASE > 6
        or diagnosticSpawned or not state then return 0 end
    diagnosticSpawned = true
    local pawn = state.pawn
    local world = valid(pawn) and quiet(function() return pawn:GetWorld() end) or nil
    local location = valid(pawn) and quiet(function() return pawn:K2_GetActorLocation() end) or nil
    local rotation = valid(pawn) and quiet(function() return pawn:K2_GetActorRotation() end) or nil
    if not valid(world) or not location or not rotation then
        log("diagnostic spawn prerequisites unavailable")
        return 0
    end
    local spawned = 0
    for position, record in pairs(cachedRecords) do
        local classPath = record.kind == "skeletal"
            and "/Script/Engine.SkeletalMeshActor"
            or "/Script/Engine.StaticMeshActor"
        log(string.format("diagnostic spawn begin position=%s class=%s",
            tostring(position), classPath))
        local actorClass = quiet(function() return StaticFindObject(classPath) end)
        local actor = valid(actorClass) and quiet(function()
            return world:SpawnActor(actorClass, location, rotation)
        end) or nil
        log(string.format("diagnostic spawn returned position=%s nonnil=%s",
            tostring(position), tostring(actor ~= nil)))
        if actor ~= nil then
            spawned = spawned + 1
            if DIAGNOSTIC_PHASE >= 6 then
                log(string.format("diagnostic safety setup begin position=%s", tostring(position)))
                quiet(function() actor:SetActorEnableCollision(false) end)
                quiet(function() actor:SetActorTickEnabled(false) end)
                log(string.format("diagnostic safety setup returned position=%s", tostring(position)))
            end
            if DIAGNOSTIC_PHASE >= 4 then
                local cached = slots["cache_" .. position]
                local mesh = cached and cached.weapon and cached.weapon.mesh or nil
                log(string.format("diagnostic assignment begin position=%s", tostring(position)))
                local component = configureMeshComponent(actor, record.kind, mesh)
                log(string.format("diagnostic assignment returned position=%s component=%s",
                    tostring(position), tostring(component ~= nil)))
                if DIAGNOSTIC_PHASE >= 6 and valid(component) then
                    quiet(function() component:SetCollisionEnabled(0) end)
                end
                if DIAGNOSTIC_PHASE >= 5 and valid(component) then
                    local playerMesh = quiet(function() return pawn:GetBodyMesh() end)
                        or quiet(function() return pawn.Mesh end)
                    local socket = record.socket
                    if not socket or socket == "None" then
                        if position == "side" then socket = "SideWeapon_Socket"
                        elseif position == "bow" then socket = "Bow_Socket"
                        elseif position == "staff" then socket = "Staff_Socket"
                        else socket = "BackWeapon_Socket" end
                    end
                    log(string.format("diagnostic attachment begin position=%s socket=%s",
                        tostring(position), tostring(socket)))
                    local attached = valid(playerMesh) and quiet(function()
                        return actor:K2_AttachToComponent(
                            playerMesh, FName.new(socket), 2, 2, 0, false)
                    end) or nil
                    log(string.format("diagnostic attachment returned position=%s result=%s",
                        tostring(position), tostring(attached)))
                end
            end
        end
    end
    return spawned
end

local function createDisplayActor(pawn, mesh, kind, socket)
    pawn = getPlayer()
    if not valid(pawn) then return nil end
    if not valid(mesh) then return nil end
    local classPath = kind == "skeletal"
        and "/Script/Engine.SkeletalMeshActor"
        or "/Script/Engine.StaticMeshActor"
    local actorClass = safe("display actor class", function() return StaticFindObject(classPath) end)
    if not valid(actorClass) then return nil end
    local world = safe("player world", function() return pawn:GetWorld() end)
    local location = safe("player location", function() return pawn:K2_GetActorLocation() end)
    local rotation = safe("player rotation", function() return pawn:K2_GetActorRotation() end)
    if not valid(world) or not location or not rotation then return nil end

    local actor = safe("spawn inert display actor", function()
        return world:SpawnActor(actorClass, location, rotation)
    end)
    if not valid(actor) then return nil end
    safe("disable actor collision", function() actor:SetActorEnableCollision(false) end)
    safe("disable actor tick", function() actor:SetActorTickEnabled(false) end)
    safe("hide pending display", function() actor:SetActorHiddenInGame(true) end)

    -- Configure while the actor, mesh, pawn, and world are all known-live in
    -- this game-thread callback. Retaining them in a delayed closure creates a
    -- race with weapon replacement and world teardown inside UE4SS.
    local display = { actor = actor, component = nil, ready = false, desiredVisible = false }
    local component = configureMeshComponent(actor, kind, mesh)
    if not valid(component) then
        log(string.format("display mesh assignment rejected for every %s component", kind))
        return display
    end
    safe("disable collision", function() component:SetCollisionEnabled(0) end)
    local currentPawn = getPlayer()
    local playerMesh = valid(currentPawn) and safe("player body mesh", function()
        return currentPawn:GetBodyMesh()
    end) or nil
    if not valid(playerMesh) and valid(currentPawn) then
        playerMesh = safe("player mesh", function() return currentPawn.Mesh end)
    end
    if not valid(playerMesh) then return display end
    local attached = safe("attach display actor", function()
        -- EAttachmentRule::SnapToTarget for location/rotation keeps the actor at
        -- the socket instead of treating its world transform as an enormous
        -- socket-relative offset. Keep relative scale.
        return actor:K2_AttachToComponent(playerMesh, FName.new(socket), 2, 2, 0, false)
    end)
    if attached == false then
        log(string.format("display attachment rejected on %s", socket))
        return display
    end
    display.component = component
    display.ready = true
    safe("final display visibility", function()
        actor:SetActorHiddenInGame(not display.desiredVisible)
    end)
    log(string.format("display ready and snapped to %s", socket))
    return display
end

local function displayFor(position, role, pawn, mesh, kind, socket)
    local key = position .. ":" .. role
    local display = displays[key]
    local meshKey = nameOf(mesh)
    if display and display.actor ~= nil then
        if display.meshKey ~= meshKey then
            setVisible(display, false)
            local component = configureMeshComponent(display.actor, kind, mesh)
            if not valid(component) then
                log(string.format("reusable %s display rejected %s mesh assignment",
                    key, tostring(kind)))
                return display
            end
            safe("disable reused component collision", function()
                component:SetCollisionEnabled(0)
            end)
            display.component = component
            display.meshKey = meshKey
            display.kind = kind
            log(string.format("reused %s display with mesh: %s", key, meshKey))
        end
        return display
    end

    local created = createDisplayActor(pawn, mesh, kind, socket)
    if created and created.actor ~= nil then
        created.meshKey = meshKey
        created.kind = kind
        displays[key] = created
        log(string.format("created %s %s on %s: %s", position, role, socket, meshKey))
    end
    return created
end

local function adoptStateWorld(state)
    if not state then return false end
    local changed = false
    if (ownerKey and ownerKey ~= state.pawnKey)
        or (ownerWorldKey and ownerWorldKey ~= state.worldKey) then
        -- The outgoing world owns the actors and invalidates every learned mesh
        -- wrapper. Forget them before any validity probe can enter UE4SS with a
        -- freed UObject pointer; persistent path metadata remains intact.
        displays = {}
        slots = {}
        changed = true
    end
    ownerKey = state.pawnKey
    ownerWorldKey = state.worldKey
    return changed
end

local function refresh(state)
    if not state then return end
    if transitionSuspended then return end
    -- Interior/exterior travel can reuse the same pawn, bypassing player-create
    -- and possession hooks while invalidating world-scoped asset wrappers.
    -- A weapon-change event can arrive while the outgoing world is tearing
    -- down. Loading assets and spawning replacements from that callback can use
    -- a transitional UWorld and crash before Lua gets an error to report. Drop
    -- every world-owned wrapper and let a delayed restore reacquire them after
    -- travel settles instead.
    if cacheLoaded and cachedAssetsInvalid() then
        cacheLoaded = false
        transitionSuspended = true
        movementRestoreQueued = false
        transitionOriginWorldKey = state.worldKey
        displays = {}
        ownerKey = nil
        if scheduleCachedRestore then
            log("deferred stale cached assets until world transition settles")
            scheduleCachedRestore("world transition")
        end
        return
    end
    if adoptStateWorld(state) then
        -- Never rebuild from the weapon event that first observes a new world.
        -- Door travel can publish the destination pawn before its components and
        -- streaming state are settled. Rebuilding here caused the game thread to
        -- stall between the first and second cosmetic display.
        transitionSuspended = true
        movementRestoreQueued = false
        transitionOriginWorldKey = state.worldKey
        cacheLoaded = false
        log("world changed; display rebuild deferred until loading screen removal completes")
        controlProbeGeneration = controlProbeGeneration + 1
        return
    end
    if DIAGNOSTIC_PHASE <= 6 then return end

    local newest = newestWeaponsByPosition()

    local wanted = {}
    for position, weapon in pairs(newest) do
            local socket = weapon.socket
            if not socket or socket == "None" then
                if position == "side" then socket = "SideWeapon_Socket"
                elseif position == "bow" then socket = "Bow_Socket"
                elseif position == "staff" then socket = "Staff_Socket"
                else socket = "BackWeapon_Socket" end
            end
            local display = displayFor(position, "weapon", state.pawn, weapon.mesh,
                weapon.kind, socket)
            wanted[position .. ":weapon"] = true
            setVisible(display, weapon.key ~= state.weaponKey)

            if valid(weapon.scabbardMesh) then
                local scabbard = displayFor(position, "scabbard", state.pawn,
                    weapon.scabbardMesh, "static", socket)
                wanted[position .. ":scabbard"] = true
                setVisible(scabbard, weapon.key ~= state.weaponKey)
            end
    end

    if ENABLE_SHIELD_DISPLAY and valid(state.shieldMesh) then
        local shieldSocket = state.shieldSocket
        if not shieldSocket or shieldSocket == "None" then shieldSocket = "Shield_Socket" end
        local shieldDisplay = displayFor("shield", "weapon", state.pawn,
            state.shieldMesh, "static", shieldSocket)
        wanted["shield:weapon"] = true
        setVisible(shieldDisplay, not state.weaponDrawn)
    end

    local obsolete = {}
    for key, _ in pairs(displays) do
        if not wanted[key] then obsolete[#obsolete + 1] = key end
    end
    for _, key in ipairs(obsolete) do destroyDisplay(key) end
end

local function rememberWeapon(slot, state)
    if DIAGNOSTIC_PHASE == 1 then return false end
    if not slot or not state or not valid(state.weaponMesh) then return false end
    adoptStateWorld(state)
    local candidate = {
        mesh = state.weaponMesh,
        key = state.weaponKey,
        kind = state.weaponKind,
        socket = state.weaponSocket,
        scabbardMesh = state.scabbardMesh,
        typeKey = state.weaponType,
        formKey = state.weaponFormKey,
    }
    local position = weaponPosition(candidate)
    if position then
        cachedRecords[position] = {
            kind = candidate.kind or "static",
            socket = candidate.socket or "None",
            meshPath = assetPath(candidate.key) or "<none>",
            scabbardPath = assetPath(nameOf(candidate.scabbardMesh)) or "<none>",
            formKey = candidate.formKey or "<none>",
        }
    end
    local current = newestWeaponsByPosition()[position]
    if current and current.key == candidate.key then
        -- Cache-restored entries predate live form capture. Enrich the shared
        -- weapon record when the player next selects it so ownership removal
        -- can also discard the already-visible cached slot.
        if (not current.formKey or current.formKey == "<none>")
            and candidate.formKey and candidate.formKey ~= "<none>" then
            current.formKey = candidate.formKey
        end
        if not valid(current.scabbardMesh) and valid(candidate.scabbardMesh) then
            current.scabbardMesh = candidate.scabbardMesh
            saveCache()
            log(string.format("added scabbard to cached %s weapon: %s",
                tostring(position), nameOf(candidate.scabbardMesh)))
        end
        slots[slot] = { weapon = current }
        return false
    end
    learnSequence = learnSequence + 1
    slots[slot] = slots[slot] or {}
    candidate.sequence = learnSequence
    slots[slot].weapon = candidate
    log(string.format("learned slot %d as %s: %s", slot, tostring(position), state.weaponKey))
    saveCache()
    return true
end

local function learn(slot, before, after)
    if not after then return end
    slots[slot] = slots[slot] or {}
    local entry = slots[slot]

    if before and before.weaponKey ~= after.weaponKey then
        local selected = valid(after.weaponMesh) and after or before
        if selected and valid(selected.weaponMesh) then
            rememberWeapon(slot, selected)
        end
    end

    refresh(after)
end

local function scheduleCapture(slot)
    if not slot or slot < 1 or slot > 8 then return end
    local now = os.clock()
    if lastPress[slot] and now - lastPress[slot] < 1.0 then return end
    lastPress[slot] = now
    pendingControllerSlot = slot
    local before = getState()
    ExecuteWithDelay(600, function()
        ExecuteInGameThread(function() learn(slot, before, getState()) end)
    end)
end

local function textValue(value)
    if value == nil then return "<none>" end
    return quiet(function() return value:ToString() end) or tostring(value)
end

local function probeFavoriteInventoryItems()
    log("favorite inventory probe started")
    local viewModels = quiet(function() return FindAllOf("VInventoryMenuViewModel") end)
    if viewModels == nil then
        log("favorite inventory probe found no inventory view model")
        return
    end
    local foundViewModel, favoriteCount, itemCount = 0, 0, 0
    for _, viewModel in ipairs(viewModels) do
        if valid(viewModel) then
            foundViewModel = foundViewModel + 1
            local inventory = quiet(function() return viewModel:GetInventory() end)
                or quiet(function() return viewModel.Items end)
            log("inventory probe viewModel=" .. nameOf(viewModel)
                .. " arrayLength=" .. tostring(quiet(function() return #inventory end)))
            if inventory ~= nil then
                local function inspectItem(element)
                        local item = quiet(function() return element:get() end) or element
                        local favorite = quiet(function() return item.bIsFavorite end)
                        itemCount = itemCount + 1
                        if itemCount <= 120 then
                            local form = quiet(function() return item.form end)
                            local index = quiet(function() return item.InventoryIndex end)
                            local itemType = quiet(function() return item.Type end)
                            local itemName = quiet(function() return item.Name end)
                            local status = quiet(function() return item.StatusFlags end)
                            local equipped = quiet(function() return item.bIsEquiped end)
                            log(string.format(
                                "inventory item name=%s inventoryIndex=%s type=%s status=%s equipped=%s favorite=%s form=%s",
                                textValue(itemName), tostring(index), tostring(itemType), tostring(status),
                                tostring(equipped), tostring(favorite), nameOf(form)))
                        end
                        if favorite == true then
                            favoriteCount = favoriteCount + 1
                            local form = quiet(function() return item.form end)
                            local index = quiet(function() return item.InventoryIndex end)
                            local itemType = quiet(function() return item.Type end)
                            local itemName = quiet(function() return item.Name end)
                            log(string.format(
                                "favorite item name=%s inventoryIndex=%s type=%s form=%s",
                                textValue(itemName), tostring(index), tostring(itemType), nameOf(form)))
                        end
                end
                if type(inventory) == "table" then
                    for _, element in ipairs(inventory) do inspectItem(element) end
                else
                    safe("inventory array iteration", function()
                        inventory:ForEach(function(_, element) inspectItem(element) end)
                    end)
                end
            end
        end
    end
    log(string.format("favorite inventory probe complete: viewModels=%d items=%d favorites=%d",
        foundViewModel, itemCount, favoriteCount))

    local function relevantQuickKeyProperty(propertyName)
        local lower = string.lower(tostring(propertyName or ""))
        return string.find(lower, "quick", 1, true)
            or string.find(lower, "key", 1, true)
            or string.find(lower, "slot", 1, true)
            or string.find(lower, "icon", 1, true)
            or string.find(lower, "item", 1, true)
            or string.find(lower, "texture", 1, true)
            or string.find(lower, "visib", 1, true)
    end
    local function inspectQuickKeyObject(object, source)
        if not valid(object) then return end
        log("quick-key object source=" .. source .. " object=" .. nameOf(object))
        local class = quiet(function() return object:GetClass() end)
        if not valid(class) then return end
        safe("quick-key property reflection", function()
            class:ForEachProperty(function(property)
                local propertyName = quiet(function() return property:GetFName():ToString() end)
                if relevantQuickKeyProperty(propertyName) then
                    local value = quiet(function() return object:GetPropertyValue(propertyName) end)
                    local rendered = (type(value) == "string" or type(value) == "number"
                        or type(value) == "boolean") and tostring(value) or nameOf(value)
                    log("quick-key property " .. tostring(propertyName) .. "=" .. rendered)
                end
            end)
        end)
    end
    local legacyMenus = quiet(function() return FindAllOf("VLegacyInventoryMenu") end) or {}
    for _, menu in ipairs(legacyMenus) do
        if valid(menu) then
            local quickKeys = quiet(function() return menu:GetQuickKeys() end)
            inspectQuickKeyObject(quickKeys, "legacy inventory GetQuickKeys")
        end
    end
    local modernMenus = quiet(function() return FindAllOf("VModernQuickKeysMenu") end) or {}
    for _, menu in ipairs(modernMenus) do inspectQuickKeyObject(menu, "modern quick-key lookup") end
end

local function clearAllRememberedWeapons(reason)
    slots = {}
    cachedRecords = {}
    pendingControllerSlot = nil
    controllerGeneration = controllerGeneration + 1
    local keys = {}
    for key, _ in pairs(displays) do keys[#keys + 1] = key end
    for _, key in ipairs(keys) do destroyDisplay(key) end
    saveCache()
    log("cleared all remembered body weapons via " .. tostring(reason)
        .. "; select remaining hotkeys once to rebuild")
end

local keySlots = {
    { Key.ONE, 1 }, { Key.TWO, 2 }, { Key.THREE, 3 }, { Key.FOUR, 4 },
    { Key.FIVE, 5 }, { Key.SIX, 6 }, { Key.SEVEN, 7 }, { Key.EIGHT, 8 },
}

for _, binding in ipairs(keySlots) do
    local key, slot = binding[1], binding[2]
    RegisterKeyBind(key, function()
        if transitionSuspended and scheduleCachedRestore then
            log("keyboard quick-key input confirmed gameplay; restoring cached displays")
            scheduleCachedRestore("player quick-key input", { 250 })
        end
        scheduleCapture(slot)
    end)
end

RegisterKeyBind(Key.ZERO, function()
    ExecuteInGameThread(function()
        clearAllRememberedWeapons("keyboard 0")
    end)
end)

local function parameterValue(parameter)
    if type(parameter) == "number" then return parameter end
    return quiet(function() return parameter:get() end)
        or quiet(function() return parameter:Get() end)
        or tonumber(parameter)
end

local function normalizeSlot(raw)
    local slot = tonumber(raw)
    if not slot then return nil end
    if slot >= 0 and slot <= 7 then slot = slot + 1 end
    if slot < 1 or slot > 8 then return nil end
    return slot
end

local function invalidateSlot(slot, reason)
    if not slot or not slots[slot] then return end
    local removed = slots[slot].weapon
    local position = weaponPosition(removed)
    slots[slot] = nil
    local cached = position and cachedRecords[position] or nil
    if cached and removed and cached.meshPath == assetPath(removed.key) then
        cachedRecords[position] = nil
    end
    log(string.format("cleared slot %d (%s)", slot, reason))
    saveCache()
    refresh(getState())
end

local function clearBodyPositionFromSlot(slot, reason)
    local selected = slots[slot] and slots[slot].weapon or nil
    local position = weaponPosition(selected)
    if not position then
        log(string.format("could not clear slot %s body position: slot is not learned", tostring(slot)))
        return
    end
    local removeKeys = {}
    for key, slotEntry in pairs(slots) do
        if slotEntry.weapon and weaponPosition(slotEntry.weapon) == position then
            removeKeys[#removeKeys + 1] = key
        end
    end
    for _, key in ipairs(removeKeys) do slots[key] = nil end
    cachedRecords[position] = nil
    pendingControllerSlot = nil
    controllerGeneration = controllerGeneration + 1
    saveCache()
    refresh(getState())
    log(string.format("cleared %s body position via slot %d (%s); no fallback retained",
        position, slot, reason))
end

local function clearEmptyIconSlots(viewModel)
    if not valid(viewModel) then return end
    local icons = quiet(function() return viewModel:GetIcons() end)
        or quiet(function() return viewModel.Icons end)
    if icons == nil then return end
    local snapshot = {}
    local function inspectIcon(slot, element)
            local icon = quiet(function() return element:get() end) or element
            if slot then snapshot[slot] = valid(icon) and nameOf(icon) or "<empty>" end
            if slot and not valid(icon) then
                invalidateSlot(slot, "empty in quick-key icon snapshot")
            end
    end
    if type(icons) == "table" then
        for slot, element in ipairs(icons) do inspectIcon(slot, element) end
    else
        pcall(function()
            icons:ForEach(function(index, element)
                inspectIcon(normalizeSlot(parameterValue(index)), element)
            end)
        end)
    end
    local parts = {}
    for slot = 1, 8 do parts[#parts + 1] = tostring(slot) .. "=" .. tostring(snapshot[slot] or "<missing>") end
    local snapshotKey = table.concat(parts, " | ")
    if snapshotKey ~= lastIconSnapshot then
        lastIconSnapshot = snapshotKey
        log("quick-key icon snapshot " .. snapshotKey)
    end
end

local function captureInventoryWheelIcons(arrayParameter)
    local icons = quiet(function() return arrayParameter:get() end) or arrayParameter
    if icons == nil then return end
    local presence = {}
    local count = 0
    local iterated = pcall(function()
        icons:ForEach(function(index, element)
            local rawIndex = tonumber(parameterValue(index))
            if rawIndex == nil then return end
            local slot = rawIndex + 1 -- UpdateIcons is a zero-based eight-entry array.
            if slot < 1 or slot > 8 then return end
            local icon = quiet(function() return element:get() end) or element
            presence[slot] = valid(icon)
            count = count + 1
        end)
    end)
    if not iterated or count == 0 then return end
    inventoryWheelPresence = presence
    inventoryWheelSnapshotValid = true
    local parts = {}
    for slot = 1, 8 do
        parts[#parts + 1] = tostring(slot) .. "="
            .. ((presence[slot] == true) and "filled" or "empty")
    end
    log("captured inventory quick-key array " .. table.concat(parts, " | "))
end

local function reconcileInventoryWheel()
    if not inventoryWheelSnapshotValid then
        log("inventory closed without a readable quick-key snapshot")
        return
    end
    inventoryWheelSnapshotValid = false
    for slot = 1, 8 do
        if inventoryWheelPresence[slot] ~= true then
            invalidateSlot(slot, "not present when inventory closed")
        end
    end
end

local function reconcileOwnedWeaponForms(viewModel)
    if not valid(viewModel) then return end
    local inventory = quiet(function() return viewModel:GetInventory() end)
        or quiet(function() return viewModel.Items end)
    if inventory == nil then return end

    local ownedForms = {}
    local itemCount = 0
    local function inspectItem(element)
        local item = quiet(function() return element:get() end) or element
        if item == nil then return end
        itemCount = itemCount + 1
        local count = tonumber(quiet(function() return item.Count end)) or 0
        local isInventoryItem = quiet(function() return item.bIsInventoryItem end)
        local form = quiet(function() return item.form end)
        if count > 0 and isInventoryItem ~= false and valid(form) then
            ownedForms[nameOf(form)] = true
        end
    end

    local iterated = false
    if type(inventory) == "table" then
        iterated = true
        for _, element in ipairs(inventory) do inspectItem(element) end
    else
        iterated = pcall(function()
            inventory:ForEach(function(_, element) inspectItem(element) end)
        end)
    end
    if not iterated then return end

    local removedPositions = {}
    local removedSlots = 0
    for slot, slotEntry in pairs(slots) do
        local weapon = slotEntry.weapon
        local formKey = weapon and weapon.formKey or nil
        if formKey and formKey ~= "<none>" and ownedForms[formKey] ~= true then
            local position = weaponPosition(weapon)
            if position then removedPositions[position] = true end
            slots[slot] = nil
            removedSlots = removedSlots + 1
        end
    end
    for position, record in pairs(cachedRecords) do
        local formKey = record.formKey
        if formKey and formKey ~= "<none>" and ownedForms[formKey] ~= true then
            cachedRecords[position] = nil
            removedPositions[position] = true
        end
    end
    if removedSlots == 0 and next(removedPositions) == nil then return end

    saveCache()
    refresh(getState())
    local positionNames = {}
    for position, _ in pairs(removedPositions) do positionNames[#positionNames + 1] = position end
    table.sort(positionNames)
    log(string.format(
        "removed %d learned slot(s) after inventory ownership changed; cleared positions=%s items=%d",
        removedSlots, table.concat(positionNames, ","), itemCount))
end

-- Reconcile when the container closes, after every transfer has settled.
-- Hooking the inherited SetInventory array setter corrupts UE4SS's native
-- function-map entry when VContainerMenuViewModel invokes it in this build.
safe("container exit ownership hook", function()
    RegisterHook("/Script/Altar.VContainerMenuViewModel:RegisterSendButtonExitHandler",
        function(viewModel)
        inventoryReconcileGeneration = inventoryReconcileGeneration + 1
        local generation = inventoryReconcileGeneration
        ExecuteWithDelay(100, function()
            if generation ~= inventoryReconcileGeneration then return end
            ExecuteInGameThread(function()
                if generation ~= inventoryReconcileGeneration then return end
                reconcileOwnedWeaponForms(viewModel)
            end)
        end)
    end)
end)

-- The wheel exposes icon changes rather than its native inventory entries.  An
-- icon change means the old learned weapon is no longer authoritative; the new
-- item is learned the first time that slot equips it.
if ENABLE_WHEEL_MUTATION_HOOKS then safe("quick-key icon hook", function()
    RegisterHook("/Script/Altar.VModernQuickKeysMenu:SetQuickKeyByIndex",
        function(_, indexParameter, textureParameter)
            local slot = normalizeSlot(parameterValue(indexParameter))
            if not slot then return end
            local texture = quiet(function() return textureParameter:get() end)
                or quiet(function() return textureParameter:Get() end)
                or textureParameter
            local iconKey = nameOf(texture)
            local previous = slotIcons[slot]
            slotIcons[slot] = iconKey
            if previous ~= nil and previous ~= iconKey then
                invalidateSlot(slot, "wheel item changed")
            end
        end)
end) end

if ENABLE_WHEEL_MUTATION_HOOKS then safe("quick-key visibility hook", function()
    RegisterHook("/Script/Altar.VModernQuickKeysMenu:SetVisibilityByIndex",
        function(_, indexParameter, visibilityParameter)
            local slot = normalizeSlot(parameterValue(indexParameter))
            local visible = quiet(function() return visibilityParameter:get() end)
            if visible == nil then visible = quiet(function() return visibilityParameter:Get() end) end
            if slot and visible == false then
                slotIcons[slot] = "<none>"
                invalidateSlot(slot, "removed from wheel")
            end
        end)
end) end

safe("controller quick-key hook", function()
    RegisterHook("/Script/Altar.VQuickKeysMenuViewModel:RegisterSendSelectedQuickKey",
        function(viewModel, keyID)
            local raw = parameterValue(keyID)
            if raw == nil then
                log("controller slot event had an unreadable KeyID")
                return
            end
            -- Altar uses zero-based indices internally; tolerate one-based values
            -- if a future game build changes the event contract.
            local slot = normalizeSlot(raw)
            if not slot then return end
            if transitionSuspended and scheduleCachedRestore then
                log("controller quick-key input confirmed gameplay; restoring cached displays")
                scheduleCachedRestore("player quick-key input", { 250 })
            end
            local now = os.time()
            if slot == controllerClearSlot
                and os.difftime(now, controllerClearStartedAt) <= 8 then
                controllerClearCount = controllerClearCount + 1
            else
                controllerClearSlot = slot
                controllerClearCount = 1
                controllerClearStartedAt = now
            end
            if controllerClearCount >= 3 then
                controllerClearSlot = nil
                controllerClearCount = 0
                clearBodyPositionFromSlot(slot, "controller triple-select clear")
                return
            end
            log(string.format("controller selected slot %s", tostring(slot)))
            pendingControllerSlot = slot
            controllerGeneration = controllerGeneration + 1
            local generation = controllerGeneration
            local before = getState()
            local beforeKey = before and before.weaponKey or "<none>"
            local delays = { 350, 700, 1100, 1700 }
            for attempt, delay in ipairs(delays) do
                local captureAttempt = attempt
                local captureDelay = delay
                ExecuteWithDelay(captureDelay, function()
                    if generation ~= controllerGeneration then return end
                    ExecuteInGameThread(function()
                        local finalSlot = pendingControllerSlot
                        local after = getState()
                        -- Visibility must follow every selection, even when a
                        -- transient/null live weapon component prevents learning
                        -- the newly equipped slot on this attempt.
                        if after then refresh(after) end
                        local changed = after and after.weaponKey ~= beforeKey
                        local finalAttempt = captureAttempt == #delays
                        if finalSlot and after and valid(after.weaponMesh) and changed then
                            rememberWeapon(finalSlot, after)
                            controllerGeneration = controllerGeneration + 1
                            log(string.format("learned controller slot %d on attempt %d: %s",
                                finalSlot, captureAttempt, after.weaponKey))
                            refresh(after)
                        end
                    end)
                end)
            end
        end)
end)

-- Reading the final icon snapshot on close is safe in this build. Unlike the
-- modern menu's SetQuickKeyByIndex/SetVisibilityByIndex Blueprint hooks, it
-- does not recurse during startup.
safe("weapon changed hook", function()
    RegisterHook("/Script/Altar.VPairedPawn:OnWeaponChanged", function()
        weaponEventGeneration = weaponEventGeneration + 1
        local generation = weaponEventGeneration
        ExecuteWithDelay(250, function()
            if generation ~= weaponEventGeneration then return end
            ExecuteInGameThread(function()
                if generation ~= weaponEventGeneration then return end
                local state = getState()
                if not state then return end
                log(string.format("weapon changed event: type=%s socket=%s mesh=%s",
                    tostring(state.weaponType), tostring(state.weaponSocket), tostring(state.weaponKey)))
                local slot = pendingControllerSlot
                if slot and valid(state.weaponMesh) then
                    rememberWeapon(slot, state)
                    pendingControllerSlot = nil
                end
                refresh(state)
            end)
        end)
    end)
end)

local restoreGeneration = 0
scheduleCachedRestore = function(reason, requestedDelays)
    if transitionSuspended and reason ~= "world transition" and reason ~= "stable world"
        and reason ~= "loading screen removed" and reason ~= "loading screen removing"
        and reason ~= "player quick-key input" and reason ~= "player load finished"
        and reason ~= "gameplay input mappings" and reason ~= "player movement input"
        and reason ~= "fade to game complete" then
        log("ignored " .. tostring(reason) .. " restore while world stability check is active")
        return
    end
    restoreGeneration = restoreGeneration + 1
    local generation = restoreGeneration

    if reason == "world transition" then
        local stableRuntimeKey = nil
        local stableSamples = 0
        local poll
        poll = function()
            ExecuteWithDelay(500, function()
                if generation ~= restoreGeneration then return end
                ExecuteInGameThread(function()
                    if generation ~= restoreGeneration then return end
                    local pawn = getPlayer()
                    local world = valid(pawn) and quiet(function() return pawn:GetWorld() end) or nil
                    local worldKey = valid(world)
                        and tostring(quiet(function() return world:GetAddress() end) or nameOf(world)) or nil
                    local bodyMesh = valid(pawn)
                        and quiet(function() return pawn:GetBodyMesh() end) or nil
                    local pawnKey = valid(pawn)
                        and tostring(quiet(function() return pawn:GetAddress() end) or nameOf(pawn)) or nil
                    local bodyKey = valid(bodyMesh)
                        and tostring(quiet(function() return bodyMesh:GetAddress() end) or nameOf(bodyMesh)) or nil
                    local worldInitialized = valid(world)
                        and quiet(function() return world.bIsWorldInitialized end) == true
                    local actorsInitialized = valid(world)
                        and quiet(function() return world.bActorsInitialized end) == true
                    local begunPlay = valid(world)
                        and quiet(function() return world.bBegunPlay end) == true
                    local tearingDown = valid(world)
                        and quiet(function() return world.bIsTearingDown end) == true
                    local runtimeKey = worldKey and pawnKey and bodyKey
                        and table.concat({ worldKey, pawnKey, bodyKey }, ":") or nil
                    local fastReady = worldInitialized and actorsInitialized
                        and begunPlay and not tearingDown
                    if runtimeKey and not tearingDown then
                        if runtimeKey == stableRuntimeKey then
                            stableSamples = stableSamples + 1
                        else
                            stableRuntimeKey = runtimeKey
                            stableSamples = 1
                        end
                    else
                        stableRuntimeKey = nil
                        stableSamples = 0
                    end
                    local requiredSamples = fastReady and 3 or 8
                    if stableSamples >= requiredSamples then
                        log(string.format(
                            "destination runtime remained stable across %d samples%s",
                            requiredSamples, fastReady and " (world ready)" or " (flag fallback)"))
                        scheduleCachedRestore("stable world", { 0 })
                    else
                        poll()
                    end
                end)
            end)
        end
        poll()
        return
    end

    local delays = requestedDelays or { 2500 }
    local clearedDisplays = false
    for _, delay in ipairs(delays) do
        local restoreDelay = delay
        ExecuteWithDelay(restoreDelay, function()
            if generation ~= restoreGeneration then return end
            ExecuteInGameThread(function()
                if not cacheLoaded or cachedAssetsInvalid() then
                    cacheLoaded = loadCache() > 0
                    if not cacheLoaded then
                        log("cached weapon metadata was not available; waiting for the next attempt")
                        return
                    else
                        log("loaded cached weapon paths without creating Unreal asset wrappers")
                    end
                end
                local state = getState()
                if state then
                    if reason ~= "continue" and not clearedDisplays then
                        -- A settled load/travel event invalidates display records
                        -- even when Unreal reuses the same pawn object name.
                        -- Forget wrappers only; the outgoing world owns teardown.
                        displays = {}
                        slots = {}
                        ownerKey = nil
                        ownerWorldKey = nil
                        clearedDisplays = true
                    end
                    local gameplayConfirmed = ALLOW_POST_LOAD_ASSET_LOADING
                        and (reason == "player movement input"
                            or reason == "player quick-key input"
                            or reason == "fade to game complete")
                    local restored = DIAGNOSTIC_PHASE >= 2
                        and restoreLoadedCachedWeapons(gameplayConfirmed) or 0
                    if restored > 0 then
                        log(string.format("restored %d cached body position(s) from game-loaded meshes",
                            restored))
                    end
                    transitionSuspended = false
                    movementRestoreQueued = false
                    transitionOriginWorldKey = nil
                    log(string.format(DIAGNOSTIC_PHASE <= 7
                        and "cache metadata observed after %s (%d ms)"
                        or "cache metadata ready after %s (%d ms); select each weapon once to display it",
                        reason, restoreDelay))
                    if VERBOSE_DIAGNOSTICS then
                        log(string.format(
                            "diagnostic phase=%d state reason=%s world=%s pawn=%s weapon=%s; lookup=%s spawn=off",
                            DIAGNOSTIC_PHASE,
                            tostring(reason), tostring(state.worldKey), tostring(state.pawnKey),
                            tostring(state.weaponKey), DIAGNOSTIC_PHASE >= 2 and "on" or "off"))
                    end
                    local diagnosticSpawns = spawnDiagnosticActors(state)
                    if diagnosticSpawns > 0 then
                        log(string.format("diagnostic spawned %d actor(s); assignment=%s attachment=%s",
                            diagnosticSpawns, DIAGNOSTIC_PHASE >= 4 and "on" or "off",
                            DIAGNOSTIC_PHASE >= 5 and "on" or "off"))
                    end
                    refresh(state)
                end
            end)
        end)
    end
end

startControlReadinessProbe = function(reason)
    controlProbeGeneration = controlProbeGeneration + 1
    local generation = controlProbeGeneration
    local sample = 0
    local readySamples = 0
    local candidateLogged = false
    local lastSnapshot = nil
    local poll
    poll = function()
        ExecuteWithDelay(250, function()
            if generation ~= controlProbeGeneration then return end
            ExecuteInGameThread(function()
                if generation ~= controlProbeGeneration then return end
                sample = sample + 1
                local controller = quiet(function() return UEHelpers:GetPlayerController() end)
                local pawn = controller and quiet(function() return controller.Pawn end) or nil
                local world = pawn and quiet(function() return pawn:GetWorld() end) or nil
                local body = pawn and quiet(function() return pawn:GetBodyMesh() end) or nil
                local moveIgnored = controller
                    and quiet(function() return controller:IsMoveInputIgnored() end) or nil
                local lookIgnored = controller
                    and quiet(function() return controller:IsLookInputIgnored() end) or nil
                local controllerKey = controller
                    and quiet(function() return controller:GetAddress() end) or nil
                local pawnKey = pawn and quiet(function() return pawn:GetAddress() end) or nil
                local worldKey = world and quiet(function() return world:GetAddress() end) or nil
                local bodyKey = body and quiet(function() return body:GetAddress() end) or nil
                local ready = controllerKey and pawnKey and worldKey and bodyKey
                    and moveIgnored == false and lookIgnored == false
                readySamples = ready and (readySamples + 1) or 0
                local snapshot = table.concat({
                    tostring(controllerKey), tostring(pawnKey), tostring(worldKey), tostring(bodyKey),
                    tostring(moveIgnored), tostring(lookIgnored), tostring(readySamples),
                }, ":")
                if snapshot ~= lastSnapshot then
                    log(string.format(
                        "control probe reason=%s sample=%d controller=%s pawn=%s world=%s body=%s moveIgnored=%s lookIgnored=%s readySamples=%d",
                        tostring(reason), sample, tostring(controllerKey), tostring(pawnKey),
                        tostring(worldKey), tostring(bodyKey), tostring(moveIgnored),
                        tostring(lookIgnored), readySamples))
                    lastSnapshot = snapshot
                end
                if readySamples >= 8 and not candidateLogged then
                    log("control probe candidate: input enabled with stable gameplay objects; no restore performed")
                    candidateLogged = true
                end
                if sample < 120 then poll() else
                    log("control probe ended after 30 seconds")
                end
            end)
        end)
    end
    poll()
end

local function beginDiagnosticTransition(reason)
    if DIAGNOSTIC_PHASE > 7 then return end
    restoreGeneration = restoreGeneration + 1
    weaponEventGeneration = weaponEventGeneration + 1
    controllerGeneration = controllerGeneration + 1
    displays = {}
    slots = {}
    ownerKey = nil
    ownerWorldKey = nil
    pendingControllerSlot = nil
    diagnosticSpawned = false
    transitionSuspended = true
    movementRestoreQueued = false
    transitionOriginWorldKey = nil
    cacheLoaded = false
    -- Cancel the obsolete readiness probe. Polling retained controller/pawn
    -- wrappers while the world is shutting down can enter UE4SS with stale
    -- objects, including during game exit.
    controlProbeGeneration = controlProbeGeneration + 1
    log("world transition began: " .. tostring(reason)
        .. "; wrappers forgotten; lookup="
        .. (DIAGNOSTIC_PHASE >= 2 and "on" or "off") .. " spawn="
        .. (DIAGNOSTIC_PHASE >= 3 and "on" or "off"))
end

local function beginNewCharacter()
    restoreGeneration = restoreGeneration + 1
    weaponEventGeneration = weaponEventGeneration + 1
    controllerGeneration = controllerGeneration + 1
    activeCharacterKey = nil
    activeSaveKey = nil
    cachePath = nil
    newGamePending = true
    cacheLoaded = false
    slots = {}
    cachedRecords = {}
    displays = {}
    ownerKey = nil
    ownerWorldKey = nil
    pendingControllerSlot = nil
    slotIcons = {}
    lastIconSnapshot = nil
    inventoryWheelPresence = {}
    inventoryWheelSnapshotValid = false
    log("new game confirmed; previous character cache detached and displays cleared")
end

local function beginSaveLoad(saveKey)
    restoreGeneration = restoreGeneration + 1
    weaponEventGeneration = weaponEventGeneration + 1
    controllerGeneration = controllerGeneration + 1
    activeSaveKey = characterFileKey(saveKey)
    activeCharacterKey = nil
    cachePath = nil
    newGamePending = false
    cacheLoaded = false
    slots = {}
    cachedRecords = {}
    displays = {}
    ownerKey = nil
    ownerWorldKey = nil
    pendingControllerSlot = nil
    log(string.format("loading isolated save cache '%s'", tostring(activeSaveKey)))
    scheduleCachedRestore("save-specific load", { 2500, 6000, 12000 })
end

safe("new-game isolation hook", function()
    RegisterHook("/Script/Altar.VMainMenuViewModel:PrepareLoadingScreenContextOnNewGame", function()
        beginNewCharacter()
    end)
end)

safe("new-character name hook", function()
    RegisterHook("/Script/Altar.VRaceSexMenuViewModel:SetPlayerNameLocalizationPair",
        function(_, namePair)
            -- Read hook parameters synchronously; UE4SS remote-parameter wrappers
            -- are not safe to retain after the callback returns.
            local pair = quiet(function() return namePair:get() end) or namePair
            local value = pair and quiet(function() return pair.Value end) or nil
            local characterName = textOf(value)
            ExecuteWithDelay(100, function()
                ExecuteInGameThread(function()
                    if activateCharacter(characterName, "character creation") then
                        log("new character cache is ready; learned positions start empty")
                    end
                end)
            end)
        end)
end)

safe("player load notification", function()
    NotifyOnNewObject("/Script/Altar.VOblivionPlayerCharacter", function()
        if not USE_LOADING_SCREEN_COMPLETION then scheduleCachedRestore("player creation") end
    end)
end)

safe("gameplay pawn possession hook", function()
    RegisterHook("/Script/Engine.Controller:Possess", function()
        if not USE_LOADING_SCREEN_COMPLETION then
            scheduleCachedRestore("gameplay pawn possession")
        end
    end)
end)

safe("main-menu load hook", function()
    RegisterHook("/Script/Altar.VMainMenuViewModel:RegisterSendClickedLoadGame", function()
        beginDiagnosticTransition("load game")
        if not USE_LOADING_SCREEN_COMPLETION then scheduleCachedRestore("load game") end
    end)
end)

safe("main-menu continue hook", function()
    RegisterHook("/Script/Altar.VMainMenuViewModel:RegisterSendClickedContinue", function()
        beginDiagnosticTransition("continue")
        -- Continue may spend a long time in seamless travel. These refreshes
        -- reuse the same cached assets and display actors; they do not reload or
        -- duplicate anything unless the gameplay pawn/world has actually changed.
        if not USE_LOADING_SCREEN_COMPLETION then
            scheduleCachedRestore("continue", { 5000, 15000, 30000 })
        end
    end)
end)

safe("post seamless travel hook", function()
    RegisterHook("/Script/Altar.VMainMenuViewModel:OnPostSeamlessTravel", function()
        beginDiagnosticTransition("post seamless travel")
        if not USE_LOADING_SCREEN_COMPLETION then
            scheduleCachedRestore("post seamless travel")
        end
    end)
end)

safe("reload save hook", function()
    RegisterHook("/Script/Altar.VLevelChangeData:ReloadSaveAfterFadeToBlack", function()
        beginDiagnosticTransition("reload save")
        if not USE_LOADING_SCREEN_COMPLETION then scheduleCachedRestore("reload save") end
    end)
end)

safe("quickload save hook", function()
    RegisterHook("/Script/Altar.VLevelChangeData:QuickLoadSaveAfterFadeToBlack", function()
        beginDiagnosticTransition("quickload")
        if not USE_LOADING_SCREEN_COMPLETION then scheduleCachedRestore("quickload") end
    end)
end)

safe("map-load suspension hook", function()
    RegisterLoadMapPreHook(function()
        beginDiagnosticTransition("load map pre-hook")
    end)
end)

safe("map-load post diagnostic hook", function()
    RegisterLoadMapPostHook(function()
        log("engine LoadMap post-hook fired; waiting for loading-screen removal")
    end)
end)

safe("loading-screen removal hook", function()
    RegisterHook("/Script/Altar.VLoadingScreen:BeginRemoveLoadingScreen", function()
        log("loading screen removal began; waiting for confirmed player input")
        if ENABLE_AUTOMATIC_COMPLETION_RESTORE then
            scheduleCachedRestore("loading screen removing", { 1500 })
        end
    end)
end)

safe("loading-screen completion hook", function()
    RegisterHook("/Script/Altar.VLoadingScreen:OnRemoveLoadingScreenEnded", function()
        log("loading screen removal completed; waiting for confirmed player input")
        if ENABLE_AUTOMATIC_COMPLETION_RESTORE then
            scheduleCachedRestore("loading screen removed", { 250 })
        end
    end)
end)

-- VEnhancedAltarPlayerController owns the actual gameplay input mappings.  These
-- signals occur later than world/pawn creation, so they do not mistake a world
-- that merely exists behind a loading screen for one that is safe to modify.
safe("player-controller load-finished hook", function()
    RegisterHook("/Script/Altar.VEnhancedAltarPlayerController:OnLoadFinished", function()
        if transitionSuspended then
            log("player controller reported load finished; waiting for confirmed player input")
            if ENABLE_AUTOMATIC_COMPLETION_RESTORE then
                scheduleCachedRestore("player load finished", { 250 })
            end
        end
    end)
end)

safe("gameplay input-mapping hook", function()
    RegisterHook("/Script/Altar.VEnhancedAltarPlayerController:SwitchToGameInputMappings", function()
        if transitionSuspended then
            log("gameplay input mappings restored; waiting for confirmed player input")
            if ENABLE_AUTOMATIC_COMPLETION_RESTORE then
                scheduleCachedRestore("gameplay input mappings", { 250 })
            end
        end
    end)
end)

local function registerGameplayInputRestoreHook(className, functionName)
    RegisterHook("/Script/Altar." .. className .. ":" .. functionName, function()
        if transitionSuspended and not movementRestoreQueued then
            movementRestoreQueued = true
            log("player input confirmed gameplay; scheduling cached display restore")
            scheduleCachedRestore("player movement input", { 50 })
        end
    end)
end

safe("gameplay-ready input hooks", function()
    registerGameplayInputRestoreHook("VEnhancedAltarPlayerController", "MovementForwardInput_Pressed")
    registerGameplayInputRestoreHook("VEnhancedAltarPlayerController", "MovementBackwardInput_Pressed")
    registerGameplayInputRestoreHook("VEnhancedAltarPlayerController", "MovementLeftInput_Pressed")
    registerGameplayInputRestoreHook("VEnhancedAltarPlayerController", "MovementRightInput_Pressed")
    registerGameplayInputRestoreHook("VAltarPlayerController", "OnJumpPressed")
    registerGameplayInputRestoreHook("VEnhancedAltarPlayerController", "TurnInput")
    registerGameplayInputRestoreHook("VEnhancedAltarPlayerController", "LookUpInput")
    registerGameplayInputRestoreHook("VEnhancedAltarPlayerController", "ReadyItemInput_Pressed")
    registerGameplayInputRestoreHook("VEnhancedAltarPlayerController", "OnDrawWeaponReleased")
end)

-- Observation-only candidates for a future input-free restore. These hooks
-- deliberately do not inspect parameters, retain wrappers, load assets, or
-- spawn displays. Compare their timestamps with the first gameplay-input log.
safe("fade-to-game completion hook", function()
    RegisterHook("/Script/Altar.VLevelChangeData:OnFadeToGameEndEventReceived", function()
        if VERBOSE_DIAGNOSTICS then
            log("fade-to-game end event received")
        end
    end)
    RegisterHook("/Script/Altar.VLevelChangeData:OnFadeToGameAnimationOver", function()
        log("fade-to-game animation completed")
        if transitionSuspended and not movementRestoreQueued then
            movementRestoreQueued = true
            scheduleCachedRestore("fade to game complete", { 50 })
        end
    end)
end)

local lastBridgeEvent = nil
local function pollIdentityBridge()
    local file = io.open(BRIDGE_PATH, "r")
    if not file then return false end
    local event = file:read("*l")
    file:close()
    if not event or event == lastBridgeEvent then return false end
    lastBridgeEvent = event
    local action, saveKey = string.match(event, "^([^\t]+)\t([^\t]*)\t")
    if not action then return false end
    ExecuteInGameThread(function()
        if action == "new" then
            beginNewCharacter()
        elseif action == "load" and saveKey ~= "" then
            beginSaveLoad(saveKey)
        elseif action == "save" and saveKey ~= "" and SUPPRESS_CACHE_WRITES then
            log("diagnostic phase suppressed cache write for completed save "
                .. tostring(characterFileKey(saveKey)))
        elseif action == "save" and saveKey ~= "" then
            activeSaveKey = characterFileKey(saveKey)
            if resolveLoadedCharacter() and activeCharacterKey then
                -- A completed save changes only the destination cache filename.
                -- Do not reactivate/reset the character here: that used to erase
                -- the in-memory back/staff records immediately before writing.
                cachePath = cachePathFor(activeCharacterKey, activeSaveKey)
                newGamePending = false
                saveCache()
            else
                log("save identity received; snapshot deferred until character is available")
            end
        end
    end)
    return false
end

safe("native save identity bridge", function()
    LoopAsync(250, pollIdentityBridge)
end)

if ENABLE_SHIELD_DISPLAY then safe("weapon drawn-state hook", function()
    RegisterHook("/Script/Altar.VWeaponsPairingComponent:SetWeaponDrawn", function()
        ExecuteWithDelay(150, function()
            ExecuteInGameThread(function() refresh(getState()) end)
        end)
    end)
end) end

log("Persistent side/back/staff/bow display loaded; safe transition restoration enabled")
