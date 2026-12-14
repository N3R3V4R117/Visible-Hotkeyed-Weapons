local Probe = {}

local TAG = "[VisibleHotkeyedWeapons:Slots]"
local dumpedClasses = {}
local lastSnapshot = nil

local function log(message)
    print(string.format("%s %s\n", TAG, message))
end

local function safe(label, callback)
    local ok, result = pcall(callback)
    if not ok then
        log(string.format("%s failed: %s", label, tostring(result)))
        return nil
    end
    return result
end

local function fullName(value)
    if value == nil then return "<nil>" end
    local name = safe("GetFullName", function() return value:GetFullName() end)
    return name or tostring(value)
end

local function valueText(value)
    if value == nil then return "<nil>" end
    local luaType = type(value)
    if luaType == "string" or luaType == "number" or luaType == "boolean" then
        return tostring(value)
    end
    return fullName(value)
end

local function relevantProperty(name)
    local lower = string.lower(name)
    return string.find(lower, "quick", 1, true)
        or string.find(lower, "slot", 1, true)
        or string.find(lower, "item", 1, true)
        or string.find(lower, "form", 1, true)
        or string.find(lower, "icon", 1, true)
        or string.find(lower, "key", 1, true)
end

local function dumpProperties(object)
    local class = safe("GetClass", function() return object:GetClass() end)
    if class == nil then return end
    local className = fullName(class)
    if dumpedClasses[className] then return end
    dumpedClasses[className] = true

    log("Class " .. className)
    safe("ForEachProperty", function()
        class:ForEachProperty(function(property)
            local propertyName = safe("property name", function()
                return property:GetFName():ToString()
            end)
            if propertyName and relevantProperty(propertyName) then
                local value = safe("read " .. propertyName, function()
                    return object:GetPropertyValue(propertyName)
                end)
                log(string.format("property %s = %s", propertyName, valueText(value)))
            end
        end)
    end)
end

local function dumpArray(array)
    if array == nil then return "<nil>" end
    local count = safe("quick-key array size", function() return #array end)
    if count == nil then return valueText(array) end

    local parts = { "count=" .. tostring(count) }
    safe("quick-key array iteration", function()
        array:ForEach(function(index, element)
            local value = safe("quick-key element", function() return element:get() end)
            table.insert(parts, string.format("[%s]=%s", tostring(index), valueText(value)))
            if value ~= nil and type(value) ~= "number" and type(value) ~= "string" and type(value) ~= "boolean" then
                dumpProperties(value)
            end
        end)
    end)
    return table.concat(parts, " | ")
end

local function inspect(object)
    if object == nil then return end
    dumpProperties(object)

    local quickKeys = safe("GetQuickKeys", function() return object:GetQuickKeys() end)
    if quickKeys == nil then
        quickKeys = safe("QuickKeys property", function() return object.QuickKeys end)
    end

    local snapshot = fullName(object) .. " | " .. dumpArray(quickKeys)
    if snapshot ~= lastSnapshot then
        lastSnapshot = snapshot
        log("snapshot " .. snapshot)
    end
end

local candidateClasses = {
    "QuickKeysMenuViewModel",
    "VQuickKeysMenuViewModel",
    "QuickKeysMenu",
    "AVQuickKeysMenu",
}

function Probe.poll()
    for _, className in ipairs(candidateClasses) do
        local objects = safe("FindAllOf(" .. className .. ")", function()
            return FindAllOf(className)
        end)
        if objects then
            for _, object in ipairs(objects) do inspect(object) end
        end
    end
end

log("Read-only quick-key reflection probe loaded")
return Probe
