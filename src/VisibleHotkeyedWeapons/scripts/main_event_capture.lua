local UEHelpers = require("UEHelpers")

local TAG = "[VisibleHotkeyedWeapons:Capture]"
local slots = {}

local function log(message)
    print(string.format("%s %s\n", TAG, message))
end

local function valid(object)
    if object == nil then return false end
    local ok, result = pcall(function() return object:IsValid() end)
    return ok and result
end

local function safe(callback)
    local ok, result = pcall(callback)
    return ok and result or nil
end

local function nameOf(object)
    if not valid(object) then return "<none>" end
    return safe(function() return object:GetFullName() end) or tostring(object)
end

local function meshFromComponent(component, skeletal)
    if not valid(component) then return nil end
    if skeletal then
        return safe(function() return component:GetSkeletalMeshAsset() end)
            or safe(function() return component.SkeletalMesh end)
    end
    return safe(function() return component:GetStaticMesh() end)
        or safe(function() return component.StaticMesh end)
end

local function captureSlot(slot)
    local controller = safe(function() return UEHelpers:GetPlayerController() end)
    local pawn = valid(controller) and safe(function() return controller.Pawn end) or nil
    if not valid(pawn) then
        log(string.format("slot %d: player unavailable", slot))
        return
    end

    local pairing = safe(function() return pawn.WeaponsPairingComponent end)
    if not valid(pairing) then
        log(string.format("slot %d: WeaponsPairingComponent unavailable", slot))
        return
    end

    local weapon = safe(function() return pairing:GetEquippedWeaponActor() end)
        or safe(function() return pairing.WeaponActor end)
    local quiver = safe(function() return pairing:GetEquippedQuiverActor() end)
        or safe(function() return pairing.QuiverActor end)

    local weaponComponent = nil
    local weaponMesh = nil
    local meshKind = nil
    local scabbardMesh = nil

    if valid(weapon) then
        weaponComponent = safe(function() return weapon.MainStaticMeshComponent end)
        if valid(weaponComponent) then
            weaponMesh = meshFromComponent(weaponComponent, false)
            meshKind = "static"
        else
            weaponComponent = safe(function() return weapon.MainSkeletalMeshComponent end)
            if valid(weaponComponent) then
                weaponMesh = meshFromComponent(weaponComponent, true)
                meshKind = "skeletal"
            end
        end

        local scabbard = safe(function() return weapon.ScabbardMeshComponent end)
        scabbardMesh = meshFromComponent(scabbard, false)
    end

    local quiverComponent = valid(quiver)
        and safe(function() return quiver.MainStaticMeshComponent end) or nil
    local quiverMesh = meshFromComponent(quiverComponent, false)

    local snapshot = {
        weaponClass = valid(weapon) and safe(function() return weapon:GetClass() end) or nil,
        weaponName = nameOf(weapon),
        weaponMesh = weaponMesh,
        weaponMeshName = nameOf(weaponMesh),
        weaponMeshKind = meshKind,
        scabbardMesh = scabbardMesh,
        scabbardMeshName = nameOf(scabbardMesh),
        quiverClass = valid(quiver) and safe(function() return quiver:GetClass() end) or nil,
        quiverName = nameOf(quiver),
        quiverMesh = quiverMesh,
        quiverMeshName = nameOf(quiverMesh),
    }
    slots[slot] = snapshot

    log(string.format(
        "slot %d | weapon=%s | kind=%s | mesh=%s | scabbard=%s | quiver=%s | quiverMesh=%s",
        slot, snapshot.weaponName, tostring(snapshot.weaponMeshKind), snapshot.weaponMeshName,
        snapshot.scabbardMeshName, snapshot.quiverName, snapshot.quiverMeshName))
end

local keySlots = {
    { Key.ONE, 1 }, { Key.TWO, 2 }, { Key.THREE, 3 }, { Key.FOUR, 4 },
    { Key.FIVE, 5 }, { Key.SIX, 6 }, { Key.SEVEN, 7 }, { Key.EIGHT, 8 },
}

for _, binding in ipairs(keySlots) do
    local key = binding[1]
    local slot = binding[2]
    RegisterKeyBind(key, function()
        -- Re-fetch all UObjects after the game's quick-key equip action completes;
        -- never retain pawn/actor wrappers across the delay.
        ExecuteWithDelay(600, function()
            ExecuteInGameThread(function() captureSlot(slot) end)
        end)
    end)
end

log("Event-driven slot capture loaded; no polling and no object spawning")
