-- Holy Mountain Upgrades System for Survival Mode
-- Spawns a Castle Statue in Holy Mountains that opens the base storage UI
-- This gives players remote access to their base inventory and upgrades from Holy Mountains
--
-- The statue is placed 380 pixels to the right of the left temple statue (temple_statue_01)
-- Detection works by scanning for temple_statue entities and spawning our statue nearby
--
-- HOLY MOUNTAIN EXACT POSITIONS (measured in-game):
-- These are the bounding boxes for each Holy Mountain area:
--
-- HM1 (after Coal Mines):
--   Y: 1270 to 1525
--   X: -803 to 230
--
-- HM2 (after Snowy Depths):
--   Y: 2800 to 3035
--   X: -803 to 230
--
-- HM3 (after Hiisi Base):
--   Y: 4859 to 5070
--   X: -803 to 230
--
-- HM4 (after Underground Jungle):
--   Y: 6400 to 6620
--   X: -803 to 230
--
-- HM5 (after The Vault):
--   Y: 8440 to 8660
--   X: -803 to 230
--
-- HM6 (after Temple of the Art):
--   Y: 10490 to 10720
--   X: -803 to 230
--
-- HM7 (after Laboratory, before boss):
--   Y: 13040 to 13275
--   X: 1760 to 2693  (NOTE: Different X range than other HMs!)

local rpc = net.new_rpc_namespace()

-- Use centralized inventory utilities
local inventory_util = dofile_once("mods/quant.ew/files/system/survival/inventory_util.lua")

local holy_mountain_upgrades = {}

-- Reference to other modules (set by survival.lua)
local kammi_house = nil
local base_storage = nil
local base_upgrades_module = nil

function holy_mountain_upgrades.set_kammi_house(kh)
    kammi_house = kh
end

function holy_mountain_upgrades.set_base_storage(bs)
    base_storage = bs
end

function holy_mountain_upgrades.set_base_upgrades(bu)
    base_upgrades_module = bu
end

-- GUI for interaction prompt and unlock notification
local gui = nil
local notification_gui = nil

-- State tracking
local state = {
    -- Track which temple statues we've already processed (by entity ID)
    processed_statues = {},
    
    -- Track our spawned upgrade statues (by position key)
    spawned_upgrade_statues = {},
    
    -- Currently nearby upgrade statue (for interaction)
    nearby_statue = nil,
    nearby_statue_pos = nil,
    
    -- UI state
    show_prompt = false,
    
    -- Last visited Holy Mountain position (for fallback respawn)
    last_holy_mountain = nil,  -- {x, y}
    
    -- Holy Mountain level tracking
    visited_levels = {},           -- Table of visited levels: {[level] = true}
    highest_level_reached = 0,     -- Highest holy mountain level reached
    holy_mountain_count = 0,       -- Number of unique holy mountains visited
    
    -- Unlock notification state
    notification_active = false,
    notification_start_frame = 0,
    notification_text = "",
    notification_subtext = "",

    -- Base Portal state (unlocked when HM7 is reached by ANY player)
    base_portal_unlocked = false,
    base_portal_entity = nil,  -- Current portal entity ID
}

-- Configuration
local STATUE_OFFSET_X = 380  -- Pixels to the right of left statue
local STATUE_OFFSET_Y = 0
local INTERACT_DISTANCE = 40      -- Distance to show "Press E" prompt
local DEPOSIT_DISTANCE = 120      -- Larger distance for item deposits
local INTERACT_COOLDOWN_FRAMES = 60
local SCAN_INTERVAL_FRAMES = 60  -- How often to scan for new temple statues

-- Level tracking configuration
local LEVEL_DIVISOR = 512         -- Y position divisor for level calculation (same as vanilla temple_pos_to_id)
local MIN_LEVEL_FOR_TRACKING = 2  -- Minimum level to start tracking (first HM is around level 2-3)

-- Notification configuration
local NOTIFICATION_DURATION_FRAMES = 240  -- 4 seconds at 60fps
local NOTIFICATION_FADE_IN_FRAMES = 30    -- 0.5 second fade in
local NOTIFICATION_FADE_OUT_FRAMES = 60   -- 1 second fade out

-- Track last interaction and scan frames
local last_interact_frame = 0
local last_scan_frame = 0

-- Forward declarations for local functions (required for Lua's scoping)
local save_visited_levels_to_globals
local load_visited_levels_from_globals
local trigger_upgrade_unlock
local show_upgrade_notification
local hide_upgrade_notification
local spawn_base_portal
local destroy_base_portal
local update_base_portal
local unlock_base_portal

-- ============================================================================
-- HOLY MOUNTAIN LEVEL CALCULATION
-- ============================================================================

-- Calculate holy mountain level from Y position
-- Uses the same formula as vanilla temple_pos_to_id() for consistency
local function calculate_holy_mountain_level(pos_y)
    return math.floor(pos_y / LEVEL_DIVISOR)
end

-- Convert level back to approximate Y position (center of that level band)
local function level_to_y_position(level)
    return (level * LEVEL_DIVISOR) + (LEVEL_DIVISOR / 2)
end

-- Holy Mountain bounding boxes (measured in-game)
-- Format: { y_min, y_max, x_min, x_max }
local HOLY_MOUNTAIN_BOUNDS = {
    [1] = { y_min = 1270, y_max = 1525, x_min = -803, x_max = 230 },   -- After Coal Mines
    [2] = { y_min = 2800, y_max = 3035, x_min = -803, x_max = 230 },   -- After Snowy Depths
    [3] = { y_min = 4859, y_max = 5070, x_min = -803, x_max = 230 },   -- After Hiisi Base
    [4] = { y_min = 6400, y_max = 6620, x_min = -803, x_max = 230 },   -- After Underground Jungle
    [5] = { y_min = 8440, y_max = 8660, x_min = -803, x_max = 230 },   -- After The Vault
    [6] = { y_min = 10490, y_max = 10720, x_min = -803, x_max = 230 }, -- After Temple of the Art
    [7] = { y_min = 13040, y_max = 13275, x_min = 1760, x_max = 2693 }, -- After Laboratory (different X!)
}

-- Check if a position is inside a specific Holy Mountain
local function is_in_holy_mountain(pos_x, pos_y, hm_number)
    local bounds = HOLY_MOUNTAIN_BOUNDS[hm_number]
    if not bounds then return false end

    return pos_x >= bounds.x_min and pos_x <= bounds.x_max and
           pos_y >= bounds.y_min and pos_y <= bounds.y_max
end

-- Get which Holy Mountain number (1-7) a position is in, or nil if not in any
local function get_holy_mountain_at_position(pos_x, pos_y)
    for hm_number = 1, 7 do
        if is_in_holy_mountain(pos_x, pos_y, hm_number) then
            return hm_number
        end
    end
    return nil
end

-- Get the actual Holy Mountain number (1-7) based on Y position only
-- This is used when we only have Y (e.g., from temple statue detection)
-- Falls back to Y-range detection when X is unknown
local function get_holy_mountain_number_from_y(pos_y)
    -- Use Y ranges from the bounding boxes
    if pos_y >= 1270 and pos_y <= 1525 then
        return 1  -- First HM (after Coal Mines)
    elseif pos_y >= 2800 and pos_y <= 3035 then
        return 2  -- Second HM (after Snowy Depths)
    elseif pos_y >= 4859 and pos_y <= 5070 then
        return 3  -- Third HM (after Hiisi Base)
    elseif pos_y >= 6400 and pos_y <= 6620 then
        return 4  -- Fourth HM (after Underground Jungle)
    elseif pos_y >= 8440 and pos_y <= 8660 then
        return 5  -- Fifth HM (after The Vault)
    elseif pos_y >= 10490 and pos_y <= 10720 then
        return 6  -- Sixth HM (after Temple of the Art)
    elseif pos_y >= 13040 and pos_y <= 13275 then
        return 7  -- Seventh HM (after Laboratory)
    else
        return nil  -- Not in any known Holy Mountain Y range
    end
end

-- ============================================================================
-- LEVEL TRACKING AND UPGRADE UNLOCKING
-- ============================================================================

-- Check if a level has already been visited
local function is_level_visited(level)
    return state.visited_levels[level] == true
end

-- Mark a level as visited and trigger upgrade unlock if it's new
-- This version takes the HM number directly (already determined by caller)
-- NOTE: Unlocks are LOCAL per player, EXCEPT for holy mountain #7 which is shared
local function visit_holy_mountain_level_direct(level, actual_hm_number)
    -- Skip if level too low (probably not a real holy mountain)
    if level < MIN_LEVEL_FOR_TRACKING then
        return false
    end

    -- Check if this is a new level
    if is_level_visited(level) then
        print("[Survival] Holy Mountain level " .. level .. " already visited")
        return false
    end

    -- Mark as visited
    state.visited_levels[level] = true
    state.holy_mountain_count = state.holy_mountain_count + 1

    -- Update highest level
    if level > state.highest_level_reached then
        state.highest_level_reached = level
    end

    -- Save to Globals for persistence
    save_visited_levels_to_globals()

    print("[Survival] NEW Holy Mountain reached! Level: " .. level ..
          " (Holy Mountain #" .. actual_hm_number .. ")")

    -- Trigger upgrade unlock based on ACTUAL HM number (depth-based)
    trigger_upgrade_unlock(actual_hm_number)

    -- ONLY sync Holy Mountain #7 to other players (shared unlock)
    if actual_hm_number >= 7 then
        rpc.holy_mountain_7_reached()
    end

    return true
end

-- Save visited levels to Globals for persistence
save_visited_levels_to_globals = function()
    -- Convert visited_levels table to a comma-separated string of levels
    local levels = {}
    for level, _ in pairs(state.visited_levels) do
        table.insert(levels, tostring(level))
    end
    local levels_str = table.concat(levels, ",")
    
    GlobalsSetValue("survival_visited_hm_levels", levels_str)
    GlobalsSetValue("survival_highest_hm_level", tostring(state.highest_level_reached))
    GlobalsSetValue("survival_holy_mountain_count", tostring(state.holy_mountain_count))
    GlobalsSetValue("survival_base_portal_unlocked", state.base_portal_unlocked and "1" or "0")

    print("[Survival] Saved visited levels: " .. levels_str)
end

-- Load visited levels from Globals
load_visited_levels_from_globals = function()
    local levels_str = GlobalsGetValue("survival_visited_hm_levels", "")
    local highest = tonumber(GlobalsGetValue("survival_highest_hm_level", "0")) or 0
    local count = tonumber(GlobalsGetValue("survival_holy_mountain_count", "0")) or 0
    
    state.visited_levels = {}
    state.highest_level_reached = highest
    state.holy_mountain_count = count

    if levels_str ~= "" then
        for level_str in string.gmatch(levels_str, "[^,]+") do
            local level = tonumber(level_str)
            if level then
                state.visited_levels[level] = true
            end
        end
        print("[Survival] Loaded visited HM levels: " .. levels_str ..
              " (highest: " .. highest .. ", count: " .. count .. ")")
    end

    print("[Survival] Base portal unlocked: " .. tostring(state.base_portal_unlocked))
end

-- ============================================================================
-- UPGRADE UNLOCK SYSTEM
-- ============================================================================

-- Trigger an upgrade unlock based on holy mountain number
-- NOTE: These are LOCAL unlocks - each player unlocks their own upgrades
trigger_upgrade_unlock = function(holy_mountain_number)
    -- Determine what upgrade to unlock based on which holy mountain this is
    local upgrade_names = {
        [1] = { name = "Digging Tool", desc = "Unlock digging tools to help you explore!" },
        [2] = { name = "Homing Technology", desc = "Unlock homing and teleportation spells!" },
        [3] = { name = "Room Clearing", desc = "Unlock powerful room-clearing spells!" },
        [4] = { name = "Resistances", desc = "Unlock immunity perks!" },
        [5] = { name = "Wand Building", desc = "Unlock wand-enhancing spells!" },
        [6] = { name = "Wand Upgrades", desc = "Unlock wand-focused perks!" },
        [7] = { name = "Base Portal", desc = "Base portal unlocked for ALL players!" },
    }
    
    local unlock_info = upgrade_names[holy_mountain_number]
    
    if unlock_info then
        -- Show notification
        local title = "UPGRADE UNLOCKED"
        if holy_mountain_number == 7 then
            title = "TEAM UPGRADE UNLOCKED"
        end
        show_upgrade_notification(title, unlock_info.name)
        
        -- Notify base_upgrades module if available
        if base_upgrades_module and base_upgrades_module.on_holy_mountain_reached then
            base_upgrades_module.on_holy_mountain_reached(holy_mountain_number)
        end

        -- Special handling for Holy Mountain 7 - unlock base portal for ALL players
        if holy_mountain_number >= 7 then
            unlock_base_portal()
        end

        GamePrint("Holy Mountain #" .. holy_mountain_number .. ": " .. unlock_info.name .. " - " .. unlock_info.desc)
    end
end

-- Show the "Upgrade Unlocked" notification
show_upgrade_notification = function(title, subtitle)
    state.notification_active = true
    state.notification_start_frame = GameGetFrameNum()
    state.notification_text = title or "UPGRADE UNLOCKED"
    state.notification_subtext = subtitle or ""
    
    print("[Survival] Showing notification: " .. state.notification_text .. " - " .. state.notification_subtext)
end

-- Hide the notification (called automatically after duration)
hide_upgrade_notification = function()
    state.notification_active = false
    state.notification_text = ""
    state.notification_subtext = ""
end

-- ============================================================================
-- BASE PORTAL SYSTEM
-- ============================================================================

-- Spawn the base portal 100px above the base center
spawn_base_portal = function()
    -- Only spawn if base exists
    if not kammi_house or not kammi_house.is_placed() then
        print("[Survival] Cannot spawn base portal - no base placed")
        return false
    end

    -- Get base position
    local base_pos = kammi_house.get_position()
    if not base_pos then
        print("[Survival] Cannot spawn base portal - no base position")
        return false
    end

    -- Destroy existing portal if it exists
    destroy_base_portal()

    -- Spawn portal 100px above base center
    local portal_x = base_pos.x
    local portal_y = base_pos.y - 100

    local portal_entity = EntityLoad("mods/quant.ew/files/system/survival/entities/portal_base.xml", portal_x, portal_y)
    if portal_entity and portal_entity ~= 0 then
        -- Tag it for tracking
        EntityAddTag(portal_entity, "survival_base_portal")

        -- Store the entity ID
        state.base_portal_entity = portal_entity

        print("[Survival] Base portal spawned at " .. portal_x .. ", " .. portal_y)
        return true
    end

    print("[Survival] Failed to spawn base portal")
    return false
end

-- Destroy the current base portal
destroy_base_portal = function()
    if state.base_portal_entity and EntityGetIsAlive(state.base_portal_entity) then
        EntityKill(state.base_portal_entity)
        print("[Survival] Base portal destroyed")
    end
    state.base_portal_entity = nil
end

-- Check if base portal should exist and spawn/destroy accordingly
-- force_respawn: if true, destroys existing portal and spawns a new one (for relocation)
update_base_portal = function(force_respawn)
    if state.base_portal_unlocked then
        if force_respawn then
            -- Force respawn - destroy old and create new
            destroy_base_portal()
            spawn_base_portal()
        elseif not (state.base_portal_entity and EntityGetIsAlive(state.base_portal_entity)) then
            -- Portal should exist but doesn't - spawn it
            spawn_base_portal()
        end
    else
        -- Portal should not exist - destroy if present
        destroy_base_portal()
    end
end

-- Unlock the base portal (called when HM7 is reached)
unlock_base_portal = function()
    if not state.base_portal_unlocked then
        state.base_portal_unlocked = true
        GlobalsSetValue("survival_base_portal_unlocked", "1")
        print("[Survival] Base portal unlocked!")

        -- Spawn the portal
        update_base_portal()
    end
end

-- ============================================================================
-- STATUE DETECTION AND SPAWNING
-- ============================================================================

-- Generate a unique position key for tracking
local function get_position_key(x, y)
    -- Round to nearest 100 pixels to handle slight position variations
    local rx = math.floor(x / 100) * 100
    local ry = math.floor(y / 100) * 100
    return rx .. "_" .. ry
end

-- Scan the world for temple_statue_01 entities and spawn our upgrade statues nearby
-- Track which HMs we've already triggered (separate from visited_levels for statue-less HMs)
local triggered_hms = {}

local function scan_and_spawn_upgrade_statues()
    local current_frame = GameGetFrameNum()
    
    -- Only scan periodically to avoid performance issues
    if current_frame - last_scan_frame < SCAN_INTERVAL_FRAMES then
        return
    end
    last_scan_frame = current_frame
    
    -- Get player position for HM detection
    local player = ctx.my_player and ctx.my_player.entity
    local px, py = nil, nil
    if player and EntityGetIsAlive(player) then
        px, py = EntityGetTransform(player)
    end
    
    -- DIRECT PLAYER POSITION CHECK: Detect if player is in any Holy Mountain
    -- This works even if there's no temple statue (like HM7 which is different)
    if px and py then
        local player_hm = get_holy_mountain_at_position(px, py)
        if player_hm and not triggered_hms[player_hm] then
            triggered_hms[player_hm] = true
            local hm_level = calculate_holy_mountain_level(py)
            
            print("[Survival] Player detected in Holy Mountain #" .. player_hm .. 
                  " at position " .. px .. "," .. py .. " (level " .. hm_level .. ")")
            
            -- For HM7, spawn the statue at a fixed position (no temple_statue_01 there)
            if player_hm == 7 then
                local hm7_statue_x = 2211
                local hm7_statue_y = 13155
                local pos_key = get_position_key(hm7_statue_x, hm7_statue_y)
                
                if not state.spawned_upgrade_statues[pos_key] then
                    local upgrade_statue = EntityLoad("data/entities/props/furniture_castle_statue.xml", hm7_statue_x, hm7_statue_y)
                    
                    if upgrade_statue and upgrade_statue ~= 0 then
                        EntityAddTag(upgrade_statue, "survival_upgrade_statue")
                        
                        local damage_model = EntityGetFirstComponentIncludingDisabled(upgrade_statue, "DamageModelComponent")
                        if damage_model then
                            ComponentSetValue2(damage_model, "max_hp", 50000)
                            ComponentSetValue2(damage_model, "hp", 50000)
                        end
                        
                        state.spawned_upgrade_statues[pos_key] = {
                            entity = upgrade_statue,
                            x = hm7_statue_x,
                            y = hm7_statue_y,
                            level = hm_level,
                            hm_number = 7,
                        }
                        
                        -- Track as last holy mountain for respawn
                        state.last_holy_mountain = { x = hm7_statue_x, y = hm7_statue_y - 20 }
                        GlobalsSetValue("survival_last_holy_mountain_x", tostring(hm7_statue_x))
                        GlobalsSetValue("survival_last_holy_mountain_y", tostring(hm7_statue_y - 20))
                        
                        print("[Survival] HM7 upgrade statue spawned at fixed position " .. hm7_statue_x .. ", " .. hm7_statue_y)
                    end
                end
            end
            
            -- Trigger unlock for this HM
            if not is_level_visited(hm_level) then
                visit_holy_mountain_level_direct(hm_level, player_hm)
            end
        end
    end
    
    -- Get all temple statue entities in the world
    -- temple_statue_01 is the LEFT statue in Holy Mountains
    local all_props = EntityGetWithTag("prop") or {}
    
    for _, entity in ipairs(all_props) do
        -- Skip if we've already processed this entity
        if state.processed_statues[entity] then
            goto continue
        end
        
        local filename = EntityGetFilename(entity)
        
        -- Only process temple_statue_01 (the left statue)
        if filename and string.find(filename, "temple_statue_01") then
            local sx, sy = EntityGetTransform(entity)
            if sx and sy then
                -- Mark as processed
                state.processed_statues[entity] = true
                
                -- Calculate holy mountain level from Y position (for internal tracking)
                local hm_level = calculate_holy_mountain_level(sy)
                
                -- Determine which Holy Mountain this is using bounding boxes
                -- Use player position if available (more accurate), otherwise use statue position
                local detect_x = px or sx
                local detect_y = py or sy
                local actual_hm = get_holy_mountain_at_position(detect_x, detect_y)
                if not actual_hm then
                    -- Fallback to Y-only detection using statue position
                    actual_hm = get_holy_mountain_number_from_y(sy)
                end
                
                -- Check if we already spawned an upgrade statue near this position
                local pos_key = get_position_key(sx, sy)
                if not state.spawned_upgrade_statues[pos_key] then
                    -- Spawn our upgrade statue to the right of the temple statue
                    local spawn_x = sx + STATUE_OFFSET_X
                    local spawn_y = sy + STATUE_OFFSET_Y
                    
                    local upgrade_statue = EntityLoad("data/entities/props/furniture_castle_statue.xml", spawn_x, spawn_y)
                    
                    if upgrade_statue and upgrade_statue ~= 0 then
                        -- Tag it so we can identify it
                        EntityAddTag(upgrade_statue, "survival_upgrade_statue")
                        
                        -- Increase HP to make it more durable (50000 HP)
                        local damage_model = EntityGetFirstComponentIncludingDisabled(upgrade_statue, "DamageModelComponent")
                        if damage_model then
                            ComponentSetValue2(damage_model, "max_hp", 50000)
                            ComponentSetValue2(damage_model, "hp", 50000)
                        end
                        
                        -- Track that we spawned here with level info
                        state.spawned_upgrade_statues[pos_key] = {
                            entity = upgrade_statue,
                            x = spawn_x,
                            y = spawn_y,
                            level = hm_level,
                            hm_number = actual_hm,
                        }
                        
                        -- Track this as the last visited Holy Mountain (for fallback respawn)
                        -- Use the temple statue position as the respawn point (center of the mountain)
                        state.last_holy_mountain = { x = sx, y = sy - 20 }  -- Slightly above floor
                        GlobalsSetValue("survival_last_holy_mountain_x", tostring(sx))
                        GlobalsSetValue("survival_last_holy_mountain_y", tostring(sy - 20))
                        
                        print("[Survival] Holy Mountain upgrade statue spawned at " .. spawn_x .. ", " .. spawn_y ..
                              " (statue Y=" .. sy .. ", HM#" .. tostring(actual_hm) .. ", level " .. hm_level .. 
                              ", player at " .. tostring(px) .. "," .. tostring(py) .. ")")

                        -- Check if this is a NEW holy mountain level and trigger upgrade unlock
                        -- Pass the ACTUAL HM number directly instead of relying on position detection
                        if actual_hm then
                            visit_holy_mountain_level_direct(hm_level, actual_hm)
                        else
                            print("[Survival] WARNING: Could not determine HM number for statue at " .. sx .. "," .. sy)
                        end
                    end
                end
            end
        end
        
        ::continue::
    end
end

-- Find the closest upgrade statue to the player within a given distance
local function find_nearby_upgrade_statue_within(max_distance)
    local player = ctx.my_player and ctx.my_player.entity
    if not player or not EntityGetIsAlive(player) then
        return nil, nil
    end
    
    local px, py = EntityGetTransform(player)
    if not px then return nil, nil end
    
    -- Check all our spawned upgrade statues
    local closest_statue = nil
    local closest_pos = nil
    local closest_dist = max_distance
    
    for pos_key, statue_data in pairs(state.spawned_upgrade_statues) do
        -- Verify the statue still exists
        if statue_data.entity and EntityGetIsAlive(statue_data.entity) then
            local dx = px - statue_data.x
            local dy = py - statue_data.y
            local dist = math.sqrt(dx * dx + dy * dy)
            
            if dist < closest_dist then
                closest_dist = dist
                closest_statue = statue_data.entity
                closest_pos = { x = statue_data.x, y = statue_data.y }
            end
        end
    end
    
    return closest_statue, closest_pos
end

-- Find the closest upgrade statue for interaction (smaller distance)
local function find_nearby_upgrade_statue()
    return find_nearby_upgrade_statue_within(INTERACT_DISTANCE)
end

-- Find the closest upgrade statue for deposits (larger distance)
local function find_nearby_upgrade_statue_for_deposits()
    return find_nearby_upgrade_statue_within(DEPOSIT_DISTANCE)
end

-- ============================================================================
-- INTERACTION DETECTION
-- ============================================================================

local function check_proximity_and_prompt()
    state.show_prompt = false
    state.nearby_statue = nil
    state.nearby_statue_pos = nil
    
    -- Don't show prompt if base storage UI is already open
    if base_storage and base_storage.is_open() then
        return false
    end
    
    -- Find closest upgrade statue
    local statue, pos = find_nearby_upgrade_statue()
    
    if statue and pos then
        state.nearby_statue = statue
        state.nearby_statue_pos = pos
        state.show_prompt = true
        return true
    end
    
    return false
end

-- ============================================================================
-- UI RENDERING
-- ============================================================================

local function render_prompt()
    if not state.show_prompt then
        return
    end
    
    -- Don't render if base storage is open
    if base_storage and base_storage.is_open() then
        return
    end
    
    -- Don't show our prompt when vanilla UI is active (pause menu, wand pickup, inventory)
    if ctx.is_paused or ctx.is_wand_pickup or ctx.is_inventory_open then
        return
    end
    
    -- Don't show our prompt if there's a vanilla pickable item nearby
    -- This prevents overlapping E prompts
    if ctx.my_player and ctx.my_player.entity then
        local px, py = EntityGetTransform(ctx.my_player.entity)
        if px and py and inventory_util.is_vanilla_pickup_nearby(px, py) then
            return
        end
        -- Don't show our prompt if there's a dropped backpack nearby
        -- Dropped backpacks have higher priority than base inventory
        if px and py and inventory_util.is_dropped_backpack_nearby(px, py) then
            return
        end
    end
    
    if not gui then
        gui = GuiCreate()
    end
    
    GuiStartFrame(gui)
    
    local screen_w, screen_h = GuiGetScreenDimensions(gui)
    local text = "[ E ] Open Base"
    local text_w, text_h = GuiGetTextDimensions(gui, text)
    
    -- Position at bottom center of screen (standardized across all survival prompts)
    local text_x = (screen_w - text_w) / 2
    local text_y = screen_h - 60
    
    -- Background (NonInteractive so it doesn't block mouse clicks)
    GuiZSetForNextWidget(gui, 1)
    GuiOptionsAddForNextWidget(gui, 2)  -- GUI_OPTION.NonInteractive
    GuiImageNinePiece(gui, 8000, text_x - 5, text_y - 2, text_w + 10, text_h + 4, 1,
        "data/ui_gfx/decorations/9piece0_gray.png", "data/ui_gfx/decorations/9piece0_gray.png")
    
    -- Text (NonInteractive so it doesn't block mouse clicks)
    GuiZSetForNextWidget(gui, 0)
    GuiOptionsAddForNextWidget(gui, 2)  -- GUI_OPTION.NonInteractive
    GuiText(gui, text_x, text_y, text)
end

-- ============================================================================
-- UPGRADE UNLOCK NOTIFICATION RENDERING
-- ============================================================================

local function render_upgrade_notification()
    if not state.notification_active then
        return
    end
    
    local current_frame = GameGetFrameNum()
    local elapsed_frames = current_frame - state.notification_start_frame
    
    -- Check if notification should end
    if elapsed_frames >= NOTIFICATION_DURATION_FRAMES then
        hide_upgrade_notification()
        return
    end
    
    -- Calculate alpha for fade in/out
    local alpha = 1.0
    if elapsed_frames < NOTIFICATION_FADE_IN_FRAMES then
        -- Fade in
        alpha = elapsed_frames / NOTIFICATION_FADE_IN_FRAMES
    elseif elapsed_frames > (NOTIFICATION_DURATION_FRAMES - NOTIFICATION_FADE_OUT_FRAMES) then
        -- Fade out
        local fade_elapsed = elapsed_frames - (NOTIFICATION_DURATION_FRAMES - NOTIFICATION_FADE_OUT_FRAMES)
        alpha = 1.0 - (fade_elapsed / NOTIFICATION_FADE_OUT_FRAMES)
    end
    
    -- Clamp alpha
    alpha = math.max(0, math.min(1, alpha))
    
    -- Create notification GUI if needed
    if not notification_gui then
        notification_gui = GuiCreate()
    end
    
    GuiStartFrame(notification_gui)
    
    local screen_w, screen_h = GuiGetScreenDimensions(notification_gui)
    
    -- Main title text (centered)
    local title = state.notification_text
    local title_w, title_h = GuiGetTextDimensions(notification_gui, title)  -- Normal size

    -- Calculate vertical position (upper-center of screen)
    local title_y = screen_h * 0.25

    -- Subtitle text
    local subtitle = state.notification_subtext
    local subtitle_w, subtitle_h = GuiGetTextDimensions(notification_gui, subtitle)

    -- Calculate horizontal positions (centered)
    local title_x = (screen_w - title_w) / 2
    local subtitle_x = (screen_w - subtitle_w) / 2
    local subtitle_y = title_y + title_h + 6  -- Reduced gap

    -- Background panel (more compact sizing)
    local content_width = math.max(title_w, subtitle_w)
    local content_height = title_h + subtitle_h + 6  -- Reduced height
    local panel_w = content_width + 20  -- Reduced padding
    local panel_h = content_height + 16  -- Reduced padding
    local panel_x = (screen_w - panel_w) / 2
    local panel_y = title_y - 6  -- Adjusted position
    
    -- Draw background with alpha
    GuiZSetForNextWidget(notification_gui, -100)
    GuiOptionsAddForNextWidget(notification_gui, 2)  -- GUI_OPTION.NonInteractive
    GuiColorSetForNextWidget(notification_gui, 0.1, 0.1, 0.15, alpha * 0.9)
    GuiImageNinePiece(notification_gui, 9500, panel_x, panel_y, panel_w, panel_h, 1,
        "data/ui_gfx/decorations/9piece0_gray.png", "data/ui_gfx/decorations/9piece0_gray.png")
    
    -- Draw border highlight
    GuiZSetForNextWidget(notification_gui, -101)
    GuiOptionsAddForNextWidget(notification_gui, 2)
    GuiColorSetForNextWidget(notification_gui, 0.9, 0.8, 0.2, alpha * 0.8)  -- Golden color
    GuiImageNinePiece(notification_gui, 9501, panel_x - 2, panel_y - 2, panel_w + 4, panel_h + 4, 1,
        "data/ui_gfx/decorations/9piece0_gray.png", "data/ui_gfx/decorations/9piece0_gray.png")
    
    -- Draw title text (golden color)
    GuiZSetForNextWidget(notification_gui, -102)
    GuiOptionsAddForNextWidget(notification_gui, 2)
    GuiColorSetForNextWidget(notification_gui, 1.0, 0.9, 0.3, alpha)  -- Bright golden
    GuiText(notification_gui, title_x, title_y, title)
    
    -- Draw subtitle text (white)
    if subtitle ~= "" then
        GuiZSetForNextWidget(notification_gui, -102)
        GuiOptionsAddForNextWidget(notification_gui, 2)
        GuiColorSetForNextWidget(notification_gui, 1.0, 1.0, 1.0, alpha)
        GuiText(notification_gui, subtitle_x, subtitle_y, subtitle)
    end
end

-- ============================================================================
-- PUBLIC API
-- ============================================================================

-- Check for interaction (E key press near statue)
function holy_mountain_upgrades.check_interaction()
    -- Don't process if base storage is already open
    if base_storage and base_storage.is_open() then
        return false
    end
    
    if not state.show_prompt then
        return false
    end
    
    -- Don't process E key if there's a vanilla pickable item nearby
    -- This prevents our interaction from stealing the E press from vanilla pickups
    if ctx.my_player and ctx.my_player.entity then
        local px, py = EntityGetTransform(ctx.my_player.entity)
        if px and py and inventory_util.is_vanilla_pickup_nearby(px, py) then
            return false
        end
        -- Don't process E key if there's a dropped backpack nearby
        -- Dropped backpacks have higher priority than base inventory
        if px and py and inventory_util.is_dropped_backpack_nearby(px, py) then
            return false
        end
    end
    
    local current_frame = GameGetFrameNum()
    if current_frame - last_interact_frame < INTERACT_COOLDOWN_FRAMES then
        return false
    end
    
    -- Check E key
    local e_pressed = InputIsKeyJustDown(18)
    
    if not e_pressed and ctx.my_player and ctx.my_player.entity then
        local controls = EntityGetFirstComponentIncludingDisabled(ctx.my_player.entity, "ControlsComponent")
        if controls then
            e_pressed = ComponentGetValue2(controls, "mButtonDownInteract")
        end
    end
    
    if e_pressed then
        last_interact_frame = current_frame
        
        -- Open the base storage UI (same UI as inside the house)
        if base_storage then
            print("[Survival] Opening base storage from Holy Mountain statue")
            base_storage.open()
        else
            GamePrint("No base established yet!")
        end
        
        return true
    end
    
    return false
end

-- Main update function (called from survival.lua on_world_update)
function holy_mountain_upgrades.on_world_update()
    -- Scan for temple statues and spawn upgrade statues near them
    -- This works regardless of how the player entered the Holy Mountain
    scan_and_spawn_upgrade_statues()

    -- Check proximity to any upgrade statue for prompt
    check_proximity_and_prompt()

    -- Check for interaction
    holy_mountain_upgrades.check_interaction()

    -- Check for item deposits near any upgrade statue (uses larger distance than prompt)
    -- The deposit zone is to the LEFT of the statue (the water pool area)
    -- But NOT so far left that it grabs perk altar items
    if base_storage then
        local _, deposit_pos = find_nearby_upgrade_statue_for_deposits()
        if deposit_pos then
            -- Zone is 150px wide, 200px tall, offset 50px to the LEFT of statue center
            -- This creates a zone covering the water pool area but not the perk altar
            -- x: -125 to 25 (mostly left of statue), y: -50 to 150 (extends down into the pool)
            base_storage.check_for_deposits_at_position(deposit_pos, { w = 150, h = 200, offset_x = -50, offset_y = 50 })
        end
    end

    -- Update base portal (spawn/destroy as needed)
    update_base_portal()
end

-- Render function (called from survival.lua on_world_update)
function holy_mountain_upgrades.render()
    render_prompt()
    render_upgrade_notification()
    -- No separate UI - we use base_storage.render_ui() which is already called in survival.lua
end

-- ============================================================================
-- FALLBACK RESPAWN SUPPORT
-- ============================================================================

-- Get the last visited Holy Mountain position (for fallback respawn when no base)
function holy_mountain_upgrades.get_last_holy_mountain()
    return state.last_holy_mountain
end

-- Load last Holy Mountain from Globals (called on init)
function holy_mountain_upgrades.load_checkpoint_from_globals()
    local saved_x = GlobalsGetValue("survival_last_holy_mountain_x", "")
    local saved_y = GlobalsGetValue("survival_last_holy_mountain_y", "")
    
    if saved_x ~= "" and saved_y ~= "" then
        local x = tonumber(saved_x)
        local y = tonumber(saved_y)
        if x and y then
            state.last_holy_mountain = { x = x, y = y }
            print("[Survival] Loaded Holy Mountain checkpoint from save: " .. x .. ", " .. y)
        end
    end
    
    -- Also load visited levels
    load_visited_levels_from_globals()

    -- Load base portal state
    state.base_portal_unlocked = GlobalsGetValue("survival_base_portal_unlocked", "0") == "1"

    -- Spawn portal if it should exist
    if state.base_portal_unlocked then
        update_base_portal()
    end
end

-- ============================================================================
-- PUBLIC API - LEVEL TRACKING
-- ============================================================================

-- Get the number of holy mountains visited
function holy_mountain_upgrades.get_holy_mountain_count()
    return state.holy_mountain_count
end

-- Get the highest level reached
function holy_mountain_upgrades.get_highest_level()
    return state.highest_level_reached
end

-- Check if a specific level has been visited
function holy_mountain_upgrades.is_level_visited(level)
    return state.visited_levels[level] == true
end

-- Get all visited levels (returns a copy)
function holy_mountain_upgrades.get_visited_levels()
    local levels = {}
    for level, _ in pairs(state.visited_levels) do
        table.insert(levels, level)
    end
    table.sort(levels)
    return levels
end

-- Manually show an upgrade notification (for testing or external triggers)
function holy_mountain_upgrades.show_notification(title, subtitle)
    show_upgrade_notification(title, subtitle)
end

-- Handle base relocation - update portal position
function holy_mountain_upgrades.on_base_relocated()
    if state.base_portal_unlocked then
        -- Force respawn portal at new base location (destroys old, spawns new)
        print("[Survival] Base relocated - moving portal to new location")
        update_base_portal(true)  -- force_respawn = true
    end
end

-- ============================================================================
-- RPC FUNCTIONS (Network sync)
-- ============================================================================

-- ONLY Holy Mountain #7 is shared with everyone
-- All other holy mountains are LOCAL unlocks per player
rpc.opts_reliable()
rpc.opts_everywhere()
function rpc.holy_mountain_7_reached()
    if ctx.rpc_peer_id ~= ctx.my_id then
        -- Another player reached the 7th holy mountain - unlock for everyone!
        local player_data = ctx.players[ctx.rpc_peer_id]
        local player_name = player_data and player_data.name or "Player"

        -- Notify base_upgrades about the shared tier 7 unlock
        if base_upgrades_module and base_upgrades_module.on_tier_7_shared_unlock then
            base_upgrades_module.on_tier_7_shared_unlock()
        end

        -- Unlock base portal for all players
        unlock_base_portal()

        -- Show notification
        show_upgrade_notification("TEAM UPGRADE UNLOCKED", "Base Portal - " .. player_name .. " reached HM7!")

        GamePrint(player_name .. " reached Holy Mountain #7 - Base portal unlocked!")
        print("[Survival] RPC: " .. player_name .. " reached HM7 - base portal unlocked")
    end
end

-- Request sync of tier 7 shared state (for late joiners)
rpc.opts_reliable()
function rpc.request_tier_7_sync()
    if ctx.is_host then
        -- Host sends tier 7 shared state
        local is_unlocked = base_upgrades_module and base_upgrades_module.is_tier_7_available() or false
        rpc.sync_tier_7(is_unlocked)
    end
end

rpc.opts_reliable()
function rpc.sync_tier_7(is_unlocked)
    if ctx.rpc_peer_id == ctx.my_id then
        return  -- Don't process our own messages
    end

    if is_unlocked then
        -- Activate shared tier 7 unlock
        if base_upgrades_module and base_upgrades_module.on_tier_7_shared_unlock then
            base_upgrades_module.on_tier_7_shared_unlock()
        end

        -- Also unlock base portal for late joiners
        unlock_base_portal()

        print("[Survival] Synced tier 7 shared unlock from host - base portal unlocked")
    end
end

return holy_mountain_upgrades
