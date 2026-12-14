return {
    enabled = true,
    debug = true,

    -- The prototype learns weapon classes as the player equips them. Set this to
    -- false if spawned display actors cause trouble while probing a game update.
    -- Safety default: never spawn live VWeapon blueprints. They execute gameplay
    -- initialization and are not suitable as cosmetic display objects.
    spawnDisplayActors = false,

    pollIntervalMs = 1000,
    maxRememberedWeapons = 8,

    sockets = {
        oneHanded = "SideWeapon_Socket",
        twoHanded = "BackWeapon_Socket",
        bow = "BackWeapon_Socket",
        staff = "BackWeapon_Socket",
    },

    -- Small offsets are intentionally zero for the first in-game probe. Multiple
    -- weapons assigned to one socket will overlap until per-slot transforms are
    -- calibrated against the shipped player skeleton.
    transforms = {
        oneHanded = { location = { X = 0, Y = 0, Z = 0 }, rotation = { Pitch = 0, Yaw = 0, Roll = 0 } },
        twoHanded = { location = { X = 0, Y = 0, Z = 0 }, rotation = { Pitch = 0, Yaw = 0, Roll = 0 } },
        bow = { location = { X = 0, Y = 0, Z = 0 }, rotation = { Pitch = 0, Yaw = 0, Roll = 0 } },
        staff = { location = { X = 0, Y = 0, Z = 0 }, rotation = { Pitch = 0, Yaw = 0, Roll = 0 } },
    },
}
