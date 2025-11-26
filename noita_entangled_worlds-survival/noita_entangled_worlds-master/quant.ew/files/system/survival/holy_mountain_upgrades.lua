-- Holy Mountain Upgrades System for Survival Mode
-- Spawns a Castle Statue in Holy Mountains that opens the base storage UI
-- This gives players remote access to their base inventory and upgrades from Holy Mountains
--
-- The statue is placed 380 pixels to the right of the left temple statue (temple_statue_01)
-- Detection works by scanning for temple_statue entities and spawning our statue nearby

local rpc = net.new_rpc_namespace()

-- Use centralized inventory utilities
local inventory_util = dofile_once("mods/quant.ew/files/system/survival/inventory_util.lua")

local holy_mountain_upgrades = {}

-- Reference to other modules (set by survival.lua)
local kammi_house = nil
local base_storage = nil

function holy_mountain_upgrades.set_kammi_house(kh)
    kammi_house = kh
end

function holy_mountain_upgrades.set_base_storage(bs)
    base_storage = bs
end

-- GUI for interaction prompt
local gui = nil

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
}

-- Configuration
local STATUE_OFFSET_X = 380  -- Pixels to the right of left statue
local STATUE_OFFSET_Y = 0
local INTERACT_DISTANCE = 40      -- Distance to show "Press E" prompt
local DEPOSIT_DISTANCE = 120      -- Larger distance for item deposits
local INTERACT_COOLDOWN_FRAMES = 60
local SCAN_INTERVAL_FRAMES = 60  -- How often to scan for new temple statues

-- Track last interaction and scan frames
local last_interact_frame = 0
local last_scan_frame = 0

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
local function scan_and_spawn_upgrade_statues()
    local current_frame = GameGetFrameNum()
    
    -- Only scan periodically to avoid performance issues
    if current_frame - last_scan_frame < SCAN_INTERVAL_FRAMES then
        return
    end
    last_scan_frame = current_frame
    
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
                
                -- Check if we already spawned an upgrade statue near this position
                local pos_key = get_position_key(sx, sy)
                if not state.spawned_upgrade_statues[pos_key] then
                    -- Spawn our upgrade statue to the right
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
                        
                        -- Track that we spawned here
                        state.spawned_upgrade_statues[pos_key] = {
                            entity = upgrade_statue,
                            x = spawn_x,
                            y = spawn_y,
                        }
                        
                        -- Track this as the last visited Holy Mountain (for fallback respawn)
                        -- Use the temple statue position as the respawn point (center of the mountain)
                        state.last_holy_mountain = { x = sx, y = sy - 20 }  -- Slightly above floor
                        GlobalsSetValue("survival_last_holy_mountain_x", tostring(sx))
                        GlobalsSetValue("survival_last_holy_mountain_y", tostring(sy - 20))
                        
                        print("[Survival] Holy Mountain upgrade statue spawned at " .. spawn_x .. ", " .. spawn_y .. " (near temple statue at " .. sx .. ", " .. sy .. ")")
                        print("[Survival] Last Holy Mountain checkpoint set: " .. sx .. ", " .. (sy - 20))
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
end

-- Render function (called from survival.lua on_world_update)
function holy_mountain_upgrades.render()
    render_prompt()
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
end

return holy_mountain_upgrades
