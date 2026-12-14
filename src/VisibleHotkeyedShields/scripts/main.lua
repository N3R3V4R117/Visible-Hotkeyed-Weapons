local UEHelpers = require("UEHelpers")

local TAG = "[VisibleHotkeyedShields]"
local config = require("visible_hotkeyed_shields_config")
local display = nil
local ownerPawnKey = nil
local ownerWorldKey = nil
local lastDiagnostic = nil
local rememberedShieldMesh = nil
local shieldSlots = {}
local pendingSlot = nil
local captureGeneration = 0
local controllerClearSlot = nil
local controllerClearCount = 0
local controllerClearStartedAt = 0
local refresh
local userProfile = os.getenv("USERPROFILE") or "."
local CACHE_PATH = userProfile
    .. "\\Documents\\My Games\\Oblivion Remastered\\Saved\\VisibleHotkeyedShields.tsv"
local cachedSlotPaths = {}
local transitionSuspended = true
local restoreGeneration = 0
local movementRestoreQueued = false

local function log(message)
    if config.debug then print(string.format("%s %s\n", TAG, message)) end
end

local function quiet(callback)
    local ok, result = pcall(callback)
    return ok and result or nil
end

local function safe(label, callback)
    local ok, result = pcall(callback)
    if not ok then log(string.format("%s failed: %s", label, tostring(result))) end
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
    return quiet(function() return object:GetFullName() end) or tostring(object)
end

local function assetPath(fullName)
    if not fullName or fullName == "<none>" then return nil end
    return string.match(fullName, "^%S+%s+(.+)$") or fullName
end

local function saveShieldCache()
    local file = io.open(CACHE_PATH, "w")
    if not file then
        log("could not write shield hotkey cache: " .. CACHE_PATH)
        return
    end
    for slot = 1, 8 do
        local record = shieldSlots[slot]
        local path = record and assetPath(record.key) or cachedSlotPaths[slot]
        if path then file:write(string.format("%d\t%s\n", slot, path)) end
    end
    file:close()
end

local function loadShieldCacheMetadata()
    local file = io.open(CACHE_PATH, "r")
    if not file then return end
    for line in file:lines() do
        local slotText, path = string.match(line, "^(%d+)\t(.+)$")
        local slot = tonumber(slotText)
        if slot and slot >= 1 and slot <= 8 and path and path ~= "" then
            cachedSlotPaths[slot] = path
        end
    end
    file:close()
    log("loaded persisted shield hotkey metadata")
end

loadShieldCacheMetadata()

local function getPlayer()
    local controller = quiet(function() return UEHelpers:GetPlayerController() end)
    local pawn = valid(controller) and quiet(function() return controller.Pawn end) or nil
    return valid(pawn) and pawn or nil
end

local function meshFromComponent(component)
    if not valid(component) then return nil end
    return quiet(function() return component:GetStaticMesh() end)
        or quiet(function() return component.StaticMesh end)
end

local function shieldComponent(shield)
    if not valid(shield) then return nil end
    local component = quiet(function() return shield.MainStaticMeshComponent end)
    if valid(component) and valid(meshFromComponent(component)) then return component end
    component = quiet(function() return shield:K2_GetRootComponent() end)
    if valid(component) and valid(meshFromComponent(component)) then return component end
    local componentClass = quiet(function()
        return StaticFindObject("/Script/Engine.StaticMeshComponent")
    end)
    if valid(componentClass) then
        component = quiet(function()
            return shield:GetComponentByClass(componentClass)
        end)
    end
    return valid(component) and component or nil
end

local function liveShieldVisible(shield, component)
    if not valid(shield) or not valid(component) then return false end
    local actorHidden = quiet(function() return shield:IsHidden() end)
    if actorHidden == nil then
        actorHidden = quiet(function() return shield:IsActorHiddenInGame() end)
    end
    local componentVisible = quiet(function() return component:IsVisible() end)
    if componentVisible == nil then
        componentVisible = quiet(function() return component.bVisible end)
    end
    return actorHidden ~= true and componentVisible ~= false
end

local function configureMesh(actor, mesh)
    local candidates = {}
    local function add(candidate)
        if candidate ~= nil then candidates[#candidates + 1] = candidate end
    end
    -- Never construct this as a literal containing optional values: ipairs
    -- stops at the first nil and can skip the generic actor's valid root.
    add(quiet(function() return actor:GetStaticMeshComponent() end))
    add(quiet(function() return actor:K2_GetRootComponent() end))
    add(quiet(function() return actor.StaticMeshComponent end))
    for _, component in ipairs(candidates) do
        if valid(component) then
            quiet(function() component:SetMobility(2) end)
            local assigned = pcall(function() component:SetStaticMesh(mesh) end)
            if not assigned then
                assigned = pcall(function() component.StaticMesh = mesh end)
            end
            local observed = assigned and meshFromComponent(component) or nil
            if valid(observed) and nameOf(observed) == nameOf(mesh) then
                return component
            end
        end
    end
    log("could not find/configure a static mesh component on cosmetic actor")
    return nil
end

local function applyTransform(actor, transform)
    if type(transform) ~= "table" then return end
    local root = quiet(function() return actor:K2_GetRootComponent() end)
    if not valid(root) then return end
    if type(transform.location) == "table" then
        safe("shield relative location", function()
            root.RelativeLocation = transform.location
        end)
    end
    if type(transform.rotation) == "table" then
        safe("shield relative rotation", function()
            root.RelativeRotation = transform.rotation
        end)
    end
    quiet(function() root:UpdateComponentToWorld() end)
end

local function setVisible(visible)
    if display and display.actor ~= nil then
        quiet(function() display.actor:SetActorHiddenInGame(not visible) end)
    end
end

local function forgetDisplay()
    -- The outgoing world owns and destroys its actors. Drop wrappers without
    -- probing them, since UE4SS may still expose stale UObject wrappers here.
    display = nil
end

local function createDisplay(pawn, mesh, socket, transform, transformKey)
    local world = quiet(function() return pawn:GetWorld() end)
    local location = quiet(function() return pawn:K2_GetActorLocation() end)
    local rotation = quiet(function() return pawn:K2_GetActorRotation() end)
    local actorClass = quiet(function()
        return StaticFindObject("/Script/Engine.StaticMeshActor")
    end)
    if not valid(world) or not location or not rotation or not valid(actorClass) then return nil end

    local actor = safe("spawn inert shield display", function()
        return world:SpawnActor(actorClass, location, rotation)
    end)
    if not valid(actor) then return nil end
    quiet(function() actor:SetActorEnableCollision(false) end)
    quiet(function() actor:SetActorTickEnabled(false) end)
    quiet(function() actor:SetActorHiddenInGame(true) end)

    local component = configureMesh(actor, mesh)
    if not valid(component) then
        log("cosmetic shield creation stopped at mesh assignment")
        return nil
    end
    quiet(function() component:SetCollisionEnabled(0) end)

    local bodyMesh = quiet(function() return pawn:GetBodyMesh() end)
    if not valid(bodyMesh) then bodyMesh = quiet(function() return pawn.Mesh end) end
    if not valid(bodyMesh) then
        log("cosmetic shield creation stopped: player body mesh unavailable")
        return nil
    end
    local attached = safe("attach shield display", function()
        return actor:K2_AttachToComponent(bodyMesh, FName.new(socket), 2, 2, 0, false)
    end)
    if attached == false then
        log("cosmetic shield attachment was rejected on " .. tostring(socket))
        return nil
    end
    applyTransform(actor, transform)
    log(string.format("created cosmetic shield on %s: %s", socket, nameOf(mesh)))
    return {
        actor = actor, component = component, meshKey = nameOf(mesh),
        socket = socket, transformKey = transformKey,
    }
end

local function attachedBackEquipment(pawn, ignoredActor)
    local bodyMesh = quiet(function() return pawn:GetBodyMesh() end)
    if not valid(bodyMesh) then bodyMesh = quiet(function() return pawn.Mesh end) end
    if not valid(bodyMesh) then return false end
    local children = quiet(function() return bodyMesh.AttachChildren end)
    if children == nil then return false end
    local shieldActorKey = display and display.actor ~= nil
        and quiet(function() return display.actor:GetAddress() end) or nil
    local ignoredActorKey = valid(ignoredActor)
        and quiet(function() return ignoredActor:GetAddress() end) or nil
    local found = false
    local function inspect(element)
            if found then return end
            local child = quiet(function() return element:get() end) or element
            if not valid(child) then return end
            local owner = quiet(function() return child:GetOwner() end)
            local ownerKey = valid(owner) and quiet(function() return owner:GetAddress() end) or nil
            if shieldActorKey and ownerKey == shieldActorKey then return end
            if ignoredActorKey and ownerKey == ignoredActorKey then return end
            local ownerHidden = valid(owner) and quiet(function() return owner:IsHidden() end) or nil
            if ownerHidden == nil and valid(owner) then
                ownerHidden = quiet(function() return owner:IsActorHiddenInGame() end)
            end
            local componentVisible = quiet(function() return child:IsVisible() end)
            if ownerHidden == true or componentVisible == false then return end
            local socket = quiet(function() return child:GetAttachSocketName():ToString() end)
                or quiet(function() return child.AttachSocketName:ToString() end)
                or ""
            local lower = string.lower(tostring(socket))
            if string.find(lower, "backweapon", 1, true)
                or string.find(lower, "staff", 1, true)
                or string.find(lower, "bow", 1, true) then
                found = true
            end
    end
    if type(children) == "table" then
        for _, element in ipairs(children) do inspect(element) end
    else
        pcall(function() children:ForEach(function(_, element) inspect(element) end) end)
    end
    return found
end

local function currentState()
    local pawn = getPlayer()
    if not pawn then return nil, "player pawn unavailable" end
    local world = quiet(function() return pawn:GetWorld() end)
    local pairing = quiet(function() return pawn.WeaponsPairingComponent end)
    if not valid(world) then return nil, "player world unavailable" end
    if not valid(pairing) then return nil, "weapons pairing component unavailable" end
    local shield = quiet(function() return pairing:GetEquippedShieldActor() end)
    local liveComponent = shieldComponent(shield)
    local liveMesh = meshFromComponent(liveComponent)
    local mesh = rememberedShieldMesh
    local weapon = quiet(function() return pairing:GetEquippedWeaponActor() end)
    local weaponSocket = valid(weapon) and quiet(function()
        return weapon:GetSheathedAttachmentSocketName():ToString()
    end) or nil
    local weaponDescription = string.lower(tostring(weaponSocket or "")
        .. " " .. nameOf(weapon))
    local unarmedWeapon = not valid(weapon)
        or string.find(weaponDescription, "fist", 1, true) ~= nil
        or string.find(weaponDescription, "unarmed", 1, true) ~= nil
        or string.find(weaponDescription, "handtohand", 1, true) ~= nil
        or string.find(weaponDescription, "hand_to_hand", 1, true) ~= nil
    local incompatibleWeapon = string.find(weaponDescription, "backweapon", 1, true) ~= nil
        or string.find(weaponDescription, "staff", 1, true) ~= nil
        or string.find(weaponDescription, "bow", 1, true) ~= nil
        or string.find(weaponDescription, "twohand", 1, true) ~= nil
    local quiver = quiet(function() return pairing:GetEquippedQuiverActor() end)
    local quiverSocket = valid(quiver) and quiet(function()
        return quiver:GetSheathedAttachmentSocketName():ToString()
    end) or nil
    local socket = nil
    if quiverSocket and quiverSocket ~= "" and quiverSocket ~= "None" then
        socket = quiverSocket
    elseif config.useShieldSheathSocket and valid(shield) then
        socket = quiet(function()
            return shield:GetSheathedAttachmentSocketName():ToString()
        end)
    end
    if not socket or socket == "" or socket == "None" then
        socket = config.fallbackSocket or "BackWeapon_Socket"
    end
    local ignoredBackActor = unarmedWeapon and weapon or nil
    local hasBackEquipment = incompatibleWeapon
        or attachedBackEquipment(pawn, ignoredBackActor)
    return {
        pawn = pawn,
        pawnKey = tostring(quiet(function() return pawn:GetAddress() end)),
        worldKey = tostring(quiet(function() return world:GetAddress() end)),
        mesh = mesh,
        meshKey = nameOf(mesh),
        liveShieldMesh = liveMesh,
        liveShieldKey = nameOf(liveMesh),
        liveShieldActor = shield,
        socket = socket,
        weaponDrawn = quiet(function() return pairing:IsWeaponDrawn() end) == true,
        unarmedWeapon = unarmedWeapon,
        shieldEquipped = valid(shield),
        incompatibleWeapon = incompatibleWeapon,
        hasBackEquipment = hasBackEquipment,
        weaponSocket = weaponSocket,
        liveShieldVisible = liveShieldVisible(shield, liveComponent),
        shieldName = nameOf(shield),
    }, nil
end

local function newestHotkeyedShield()
    local newest = nil
    for _, record in pairs(shieldSlots) do
        if valid(record.mesh) and (not newest or record.sequence > newest.sequence) then
            newest = record
        end
    end
    return newest
end

local learnSequence = 0
local function rememberShield(slot, mesh)
    if not slot or slot < 1 or slot > 8 or not valid(mesh) then return false end
    learnSequence = learnSequence + 1
    shieldSlots[slot] = {
        mesh = mesh,
        key = nameOf(mesh),
        sequence = learnSequence,
    }
    rememberedShieldMesh = mesh
    cachedSlotPaths[slot] = assetPath(nameOf(mesh))
    saveShieldCache()
    log(string.format("learned hotkey slot %d as shield: %s", slot, nameOf(mesh)))
    return true
end

local function rebuildRememberedShield()
    local newest = newestHotkeyedShield()
    rememberedShieldMesh = newest and newest.mesh or nil
end

local function invalidateShieldSlot(slot, reason)
    if not shieldSlots[slot] then return end
    shieldSlots[slot] = nil
    cachedSlotPaths[slot] = nil
    rebuildRememberedShield()
    saveShieldCache()
    setVisible(false)
    if not valid(rememberedShieldMesh) then
        local state = currentState()
        if state and valid(state.liveShieldActor) then
            quiet(function() state.liveShieldActor:SetActorHiddenInGame(false) end)
        end
    end
    log(string.format("cleared hotkey shield slot %d (%s)", slot, tostring(reason)))
end

local function clearAllShieldSlots(reason)
    shieldSlots = {}
    cachedSlotPaths = {}
    rememberedShieldMesh = nil
    captureGeneration = captureGeneration + 1
    pendingSlot = nil
    saveShieldCache()
    setVisible(false)
    local state = currentState()
    if state and valid(state.liveShieldActor) then
        quiet(function() state.liveShieldActor:SetActorHiddenInGame(false) end)
    end
    log("cleared all hotkey shield slots (" .. tostring(reason) .. ")")
end

local function captureShieldSlot(slot)
    if not slot or slot < 1 or slot > 8 then return end
    local before = currentState()
    local beforeKey = before and before.liveShieldKey or "<none>"
    pendingSlot = slot
    captureGeneration = captureGeneration + 1
    local generation = captureGeneration
    for attempt, delay in ipairs({ 300, 650, 1100, 1700 }) do
        ExecuteWithDelay(delay, function()
            if generation ~= captureGeneration then return end
            ExecuteInGameThread(function()
                if generation ~= captureGeneration then return end
                local after = currentState()
                if after and valid(after.liveShieldMesh) and after.liveShieldKey ~= beforeKey then
                    rememberShield(slot, after.liveShieldMesh)
                    pendingSlot = nil
                    captureGeneration = captureGeneration + 1
                    refresh()
                    log(string.format("captured shield from slot %d on attempt %d", slot, attempt))
                end
            end)
        end)
    end
end

local function diagnose(message)
    if message == lastDiagnostic then return end
    lastDiagnostic = message
    log(message)
end

local function beginTransition(reason)
    restoreGeneration = restoreGeneration + 1
    captureGeneration = captureGeneration + 1
    transitionSuspended = true
    movementRestoreQueued = false
    pendingSlot = nil
    display = nil
    rememberedShieldMesh = nil
    shieldSlots = {}
    ownerPawnKey = nil
    ownerWorldKey = nil
    log("world transition began: " .. tostring(reason)
        .. "; wrappers forgotten; waiting for confirmed gameplay input")
end

local function restoreAfterGameplayInput(reason)
    if not transitionSuspended then return end
    restoreGeneration = restoreGeneration + 1
    local generation = restoreGeneration
    ExecuteWithDelay(50, function()
        if generation ~= restoreGeneration then return end
        ExecuteInGameThread(function()
            if generation ~= restoreGeneration then return end
            local state = currentState()
            if not state then
                movementRestoreQueued = false
                log("confirmed input restore deferred: gameplay state unavailable")
                return
            end
            -- Adopt only the world observed after confirmed player input. Asset
            -- loading and cosmetic spawning are forbidden before this point.
            display = nil
            ownerPawnKey = state.pawnKey
            ownerWorldKey = state.worldKey
            shieldSlots = {}
            rememberedShieldMesh = nil
            for slot = 1, 8 do
                local path = cachedSlotPaths[slot]
                if path then
                    local mesh = quiet(function() return StaticFindObject(path) end)
                    if not valid(mesh) then mesh = quiet(function() return LoadAsset(path) end) end
                    if valid(mesh) then
                        learnSequence = learnSequence + 1
                        shieldSlots[slot] = {
                            mesh = mesh, key = nameOf(mesh), sequence = learnSequence,
                        }
                    end
                end
            end
            rebuildRememberedShield()
            transitionSuspended = false
            movementRestoreQueued = false
            log("restored persisted hotkey shields after " .. tostring(reason))
            refresh()
        end)
    end)
end

refresh = function()
    if config.enabled == false then return end
    if transitionSuspended then return end
    local state, stateError = currentState()
    if not state then
        diagnose("waiting: " .. tostring(stateError))
        return
    end
    if ownerPawnKey ~= state.pawnKey or ownerWorldKey ~= state.worldKey then
        beginTransition("poll observed a different pawn/world")
        return
    end
    if not valid(state.mesh) then
        setVisible(false)
        diagnose("waiting: no static mesh on equipped shield actor " .. state.shieldName)
        return
    end
    local transformKey = state.hasBackEquipment and "with" or "without"
    local transform = state.hasBackEquipment
        and config.transformWithBackEquipment
        or config.transformWithoutBackEquipment
    if not display or display.meshKey ~= state.meshKey or display.socket ~= state.socket then
        setVisible(false)
        display = createDisplay(state.pawn, state.mesh, state.socket, transform, transformKey)
    elseif display.transformKey ~= transformKey then
        applyTransform(display.actor, transform)
        display.transformKey = transformKey
        log("shield placement changed to " .. transformKey .. " back equipment")
    end
    -- The live shield belongs on the arm only while a compatible one-handed
    -- weapon is actually drawn. While sheathed, or with a bow/staff/two-handed
    -- weapon, hide the gameplay actor visually and show its cosmetic back copy.
    local shieldOnHand = state.shieldEquipped
        and state.weaponDrawn and not state.unarmedWeapon
        and not state.incompatibleWeapon
    if valid(state.liveShieldActor) then
        safe("live shield visibility", function()
            state.liveShieldActor:SetActorHiddenInGame(not shieldOnHand)
        end)
    end
    setVisible(not shieldOnHand)
    diagnose(string.format("active shield=%s socket=%s equipped=%s unarmed=%s incompatibleWeapon=%s backEquipment=%s onHand=%s weaponSocket=%s mesh=%s",
        state.shieldName, state.socket, tostring(state.shieldEquipped),
        tostring(state.unarmedWeapon), tostring(state.incompatibleWeapon),
        tostring(state.hasBackEquipment), tostring(shieldOnHand),
        tostring(state.weaponSocket), state.meshKey))
end

local function queueRefresh()
    ExecuteWithDelay(150, function()
        ExecuteInGameThread(refresh)
    end)
end

local function queueWeaponSwitchRefresh()
    -- VisibleHotkeyedWeapons may update its back actors just after the game's
    -- weapon-changed event. Recheck at several safe points so shield spacing
    -- follows the final visible attachment set instead of the transient state.
    for _, delay in ipairs({ 150, 400, 800 }) do
        ExecuteWithDelay(delay, function()
            ExecuteInGameThread(refresh)
        end)
    end
end

safe("weapon state hook", function()
    RegisterHook("/Script/Altar.VWeaponsPairingComponent:SetWeaponDrawn", queueRefresh)
end)

safe("weapon changed spacing hook", function()
    RegisterHook("/Script/Altar.VPairedPawn:OnWeaponChanged", queueWeaponSwitchRefresh)
end)

safe("shield change hook", function()
    RegisterHook("/Script/Altar.VPairedPawn:OnShieldChanged", queueRefresh)
end)

local keySlots = {
    { Key.ONE, 1 }, { Key.TWO, 2 }, { Key.THREE, 3 }, { Key.FOUR, 4 },
    { Key.FIVE, 5 }, { Key.SIX, 6 }, { Key.SEVEN, 7 }, { Key.EIGHT, 8 },
}

for _, binding in ipairs(keySlots) do
    local key, slot = binding[1], binding[2]
    RegisterKeyBind(key, function()
        restoreAfterGameplayInput("keyboard quick-key input")
        captureShieldSlot(slot)
    end)
end

RegisterKeyBind(Key.ZERO, function()
    ExecuteInGameThread(function() clearAllShieldSlots("keyboard 0") end)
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

safe("controller quick-key hook", function()
    RegisterHook("/Script/Altar.VQuickKeysMenuViewModel:RegisterSendSelectedQuickKey",
        function(_, keyID)
            local slot = normalizeSlot(parameterValue(keyID))
            if not slot then return end
            restoreAfterGameplayInput("controller quick-key input")
            local now = os.time()
            if slot == controllerClearSlot
                and os.difftime(now, controllerClearStartedAt) <= 8 then
                controllerClearCount = controllerClearCount + 1
            else
                controllerClearSlot = slot
                controllerClearCount = 1
                controllerClearStartedAt = now
            end
            if controllerClearCount >= 3 and shieldSlots[slot] then
                controllerClearSlot = nil
                controllerClearCount = 0
                invalidateShieldSlot(slot, "controller triple-select")
                return
            end
            captureShieldSlot(slot)
        end)
end)

safe("map-load suspension hook", function()
    RegisterLoadMapPreHook(function() beginTransition("load map pre-hook") end)
end)

local function registerGameplayRestoreHook(className, functionName)
    RegisterHook("/Script/Altar." .. className .. ":" .. functionName, function()
        if transitionSuspended and not movementRestoreQueued then
            movementRestoreQueued = true
            restoreAfterGameplayInput("player movement/input")
        end
    end)
end

safe("confirmed gameplay input hooks", function()
    registerGameplayRestoreHook("VEnhancedAltarPlayerController", "MovementForwardInput_Pressed")
    registerGameplayRestoreHook("VEnhancedAltarPlayerController", "MovementBackwardInput_Pressed")
    registerGameplayRestoreHook("VEnhancedAltarPlayerController", "MovementLeftInput_Pressed")
    registerGameplayRestoreHook("VEnhancedAltarPlayerController", "MovementRightInput_Pressed")
    registerGameplayRestoreHook("VAltarPlayerController", "OnJumpPressed")
    registerGameplayRestoreHook("VEnhancedAltarPlayerController", "TurnInput")
    registerGameplayRestoreHook("VEnhancedAltarPlayerController", "LookUpInput")
    registerGameplayRestoreHook("VEnhancedAltarPlayerController", "ReadyItemInput_Pressed")
    registerGameplayRestoreHook("VEnhancedAltarPlayerController", "OnDrawWeaponReleased")
end)

if config.automaticRestore ~= false then safe("fade-to-game automatic restore hook", function()
    RegisterHook("/Script/Altar.VLevelChangeData:OnFadeToGameAnimationOver", function()
        if transitionSuspended then
            log("fade-to-game animation completed; scheduling automatic shield restore")
            restoreAfterGameplayInput("fade-to-game completion")
        end
    end)
end) end

safe("shield polling", function()
    LoopAsync(config.pollIntervalMs or 500, function()
        ExecuteInGameThread(refresh)
        return false
    end)
end)

log("standalone shield-on-back display loaded")
