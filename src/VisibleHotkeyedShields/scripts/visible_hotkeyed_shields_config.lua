return {
    enabled = true,
    debug = true,
    pollIntervalMs = 500,

    -- Restore persisted shields after the same confirmed fade-to-game completion
    -- event used by VisibleHotkeyedWeapons. Input remains a fallback.
    automaticRestore = true,

    -- Follow the live arrow quiver's proven body socket when available.
    useShieldSheathSocket = false,
    fallbackSocket = "Quiver_Socket",

    -- Socket-relative adjustment in Unreal units/degrees. The outward axis can
    -- differ between sockets, so all three values are exposed for in-game tuning.
    transformWithBackEquipment = {
        -- Original public-release placement: clears staffs, bows, and back
        -- weapons without excessive overlap. Quivers do not affect spacing.
        location = { X = -8, Y = 10, Z = 8 },
        rotation = { Pitch = 0, Yaw = 0, Roll = -90 },
    },

    transformWithoutBackEquipment = {
        -- Pull inward when the shield is the only object on the back.
        location = { X = -8, Y = 10, Z = -2 },
        rotation = { Pitch = 0, Yaw = 0, Roll = -90 },
    },
}
