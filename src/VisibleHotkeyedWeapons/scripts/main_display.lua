local UEHelpers = require("UEHelpers")

local TAG = "[VisibleHotkeyedWeapons:Display]"
local slots = {}
local displays = {}
local ownerKey = nil
local lastPress = {}
local pendingControllerSlot = nil
local controllerGeneration = 0
local learnSequence = 0
local slotIcons = {}
local lastIconSnapshot = nil
local inventoryWheelPresence = {}
local inventoryWheelSnapshotValid = false
local controllerClearSlot = nil
local controllerClearCount = 0
local controllerClearStartedAt = 0
local weaponEventGeneration = 0
local ENABLE_WHEEL_MUTATION_HOOKS = false -- Blueprint UI hooks recurse during startup in this build.
local userProfile = os.getenv("USERPROFILE") or "."
local CACHE_PATH = userProfile
    .. "\\Documents\\My Games\\Oblivion Remastered\\Saved\\VisibleHotkeyedWeapons.tsv"
local cacheLoaded = false
local ENABLE_SHIELD_DISPLAY = false
local staffDiagnosticActor = nil
local staffMeshCache = {}
local scheduleCachedRestore
local transitionSuspended = false
local transitionOriginWorldKey = nil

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
    if display and display.ready and valid(display.actor) then
        safe("actor visibility", function() display.actor:SetActorHiddenInGame(not visible) end)
    end
end

local function destroyDisplay(key)
    local display = displays[key]
    if display and valid(display.actor) then
        safe("destroy replaced display", function() display.actor:K2_DestroyActor() end)
    end
    displays[key] = nil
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
    local file = io.open(CACHE_PATH, "w")
    if not file then
        log("could not open persistent weapon cache for writing")
        return
    end
    for position, weapon in pairs(newestWeaponsByPosition()) do
        file:write(table.concat({
            position,
            weapon.kind or "static",
            weapon.socket or "None",
            assetPath(weapon.key) or "<none>",
            assetPath(nameOf(weapon.scabbardMesh)) or "<none>",
        }, "\t"), "\n")
    end
    file:close()
    log(string.format("saved persistent body-position cache to %s", CACHE_PATH))
end

local function loadCache()
    local file = io.open(CACHE_PATH, "r")
    if not file then return 0 end
    local loaded = 0
    for line in file:lines() do
        local position, kind, socket, meshPath, scabbardPath =
            string.match(line, "^([^\t]+)\t([^\t]+)\t([^\t]+)\t([^\t]+)\t([^\t]+)$")
        if position and meshPath and meshPath ~= "<none>" then
            -- Migrate caches created before staffs had an independent body
            -- position. The staff socket is unambiguous even without typeKey.
            if position == "back"
                and string.find(string.lower(tostring(socket or "")), "staff", 1, true) then
                position = "staff"
            end
            local mesh = quiet(function() return LoadAsset(meshPath) end)
            local scabbard = scabbardPath ~= "<none>"
                and quiet(function() return LoadAsset(scabbardPath) end) or nil
            if valid(mesh) then
                slots["cache_" .. position] = { weapon = {
                    mesh = mesh,
                    key = nameOf(mesh),
                    kind = kind,
                    socket = socket,
                    position = position,
                    scabbardMesh = scabbard,
                    sequence = 0,
                } }
                loaded = loaded + 1
                log(string.format("restored cached %s weapon: %s", position, nameOf(mesh)))
            end
        end
    end
    file:close()
    return loaded
end

local function cachedAssetsInvalid()
    local found = false
    for key, slotEntry in pairs(slots) do
        if type(key) == "string" and string.find(key, "cache_", 1, true) == 1 then
            found = true
            if not slotEntry.weapon or not valid(slotEntry.weapon.mesh) then return true end
            if slotEntry.weapon.scabbardMesh ~= nil
                and not valid(slotEntry.weapon.scabbardMesh) then return true end
        end
    end
    return not found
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

    local display = { actor = actor, component = nil, ready = false, desiredVisible = false }
    ExecuteWithDelay(100, function()
        ExecuteInGameThread(function()
            if not valid(actor) then return end
            local component = configureMeshComponent(actor, kind, mesh)
            if not valid(component) then
                log(string.format("display mesh assignment rejected for every %s component", kind))
                return
            end
            safe("disable collision", function() component:SetCollisionEnabled(0) end)
            local currentPawn = getPlayer()
            local playerMesh = valid(currentPawn) and safe("player body mesh", function()
                return currentPawn:GetBodyMesh()
            end) or nil
            if not valid(playerMesh) and valid(currentPawn) then
                playerMesh = safe("player mesh", function() return currentPawn.Mesh end)
            end
            if not valid(playerMesh) then return end
            local attached = safe("attach display actor", function()
                -- EAttachmentRule::SnapToTarget for location/rotation keeps the
                -- actor at the socket instead of treating its world transform
                -- as an enormous socket-relative offset. Keep relative scale.
                return actor:K2_AttachToComponent(playerMesh, FName.new(socket), 2, 2, 0, false)
            end)
            if attached == false then
                log(string.format("display attachment rejected on %s", socket))
                return
            end
            display.component = component
            display.ready = true
            safe("final display visibility", function()
                actor:SetActorHiddenInGame(not display.desiredVisible)
            end)
            log(string.format("display ready and snapped to %s", socket))
        end)
    end)
    return display
end

local function displayFor(position, role, pawn, mesh, kind, socket)
    local key = position .. ":" .. role
    local display = displays[key]
    local meshKey = nameOf(mesh)
    if display and display.meshKey == meshKey and valid(display.actor) then
        return display
    end

    if display then destroyDisplay(key) end

    local created = createDisplayActor(pawn, mesh, kind, socket)
    if created and valid(created.actor) then
        created.meshKey = meshKey
        displays[key] = created
        log(string.format("created %s %s on %s: %s", position, role, socket, meshKey))
    end
    return created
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
        transitionOriginWorldKey = state.worldKey
        displays = {}
        ownerKey = nil
        if scheduleCachedRestore then
            log("deferred stale cached assets until world transition settles")
            scheduleCachedRestore("world transition")
        end
        return
    end
    if ownerKey ~= state.pawnKey then
        -- During save/world transitions the old world owns and destroys these
        -- actors. Calling through stale UE4SS wrappers here can access freed
        -- objects, so only forget them locally.
        displays = {}
        ownerKey = state.pawnKey
    end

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
    if not slot or not state or not valid(state.weaponMesh) then return false end
    local candidate = {
        mesh = state.weaponMesh,
        key = state.weaponKey,
        kind = state.weaponKind,
        socket = state.weaponSocket,
        scabbardMesh = state.scabbardMesh,
        typeKey = state.weaponType,
    }
    local position = weaponPosition(candidate)
    local current = newestWeaponsByPosition()[position]
    if current and current.key == candidate.key then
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
    local cacheKey = position and ("cache_" .. position) or nil
    local cached = cacheKey and slots[cacheKey] and slots[cacheKey].weapon or nil
    if cached and removed and cached.key == removed.key then
        slots[cacheKey] = nil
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
    if transitionSuspended and reason ~= "world transition" and reason ~= "stable world" then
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
                        log("cached assets were not ready; waiting for the next restore attempt")
                    else
                        log("reacquired cached assets for the current world")
                    end
                end
                local state = getState()
                if state then
                    if reason ~= "continue" and not clearedDisplays then
                        -- A settled load/travel event invalidates display records
                        -- even when Unreal reuses the same pawn object name.
                        -- Forget wrappers only; the outgoing world owns teardown.
                        displays = {}
                        ownerKey = nil
                        clearedDisplays = true
                    end
                    transitionSuspended = false
                    transitionOriginWorldKey = nil
                    log(string.format("restoring cached body positions after %s (%d ms)",
                        reason, restoreDelay))
                    refresh(state)
                end
            end)
        end)
    end
end

safe("player load notification", function()
    NotifyOnNewObject("/Script/Altar.VOblivionPlayerCharacter", function()
        scheduleCachedRestore("player creation")
    end)
end)

safe("gameplay pawn possession hook", function()
    RegisterHook("/Script/Engine.Controller:Possess", function()
        scheduleCachedRestore("gameplay pawn possession")
    end)
end)

safe("main-menu load hook", function()
    RegisterHook("/Script/Altar.VMainMenuViewModel:RegisterSendClickedLoadGame", function()
        scheduleCachedRestore("load game")
    end)
end)

safe("main-menu continue hook", function()
    RegisterHook("/Script/Altar.VMainMenuViewModel:RegisterSendClickedContinue", function()
        -- Continue may spend a long time in seamless travel. These refreshes
        -- reuse the same cached assets and display actors; they do not reload or
        -- duplicate anything unless the gameplay pawn/world has actually changed.
        scheduleCachedRestore("continue", { 5000, 15000, 30000 })
    end)
end)

safe("post seamless travel hook", function()
    RegisterHook("/Script/Altar.VMainMenuViewModel:OnPostSeamlessTravel", function()
        scheduleCachedRestore("post seamless travel")
    end)
end)

safe("reload save hook", function()
    RegisterHook("/Script/Altar.VLevelChangeData:ReloadSaveAfterFadeToBlack", function()
        scheduleCachedRestore("reload save")
    end)
end)

safe("quickload save hook", function()
    RegisterHook("/Script/Altar.VLevelChangeData:QuickLoadSaveAfterFadeToBlack", function()
        scheduleCachedRestore("quickload")
    end)
end)

if ENABLE_SHIELD_DISPLAY then safe("weapon drawn-state hook", function()
    RegisterHook("/Script/Altar.VWeaponsPairingComponent:SetWeaponDrawn", function()
        ExecuteWithDelay(150, function()
            ExecuteInGameThread(function() refresh(getState()) end)
        end)
    end)
end) end

log("Persistent side/back/staff/bow display loaded; shield extension disabled")
