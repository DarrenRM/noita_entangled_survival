-- Kammi House System for Survival Mode
-- Uses the actual Kammi item from the game to spawn the house structure
-- Players press E near the house to enter (teleport inside)
-- Players press E inside the house to exit (teleport to entrance)

local rpc = net.new_rpc_namespace()

local kammi_house = {}

-- Reference to base_storage module (set by survival.lua)
local base_storage_ref = nil

function kammi_house.set_base_storage(bs)
    base_storage_ref = bs
end

-- GUI for interaction prompts
local gui = nil

-- House state
local house_state = {
    placed = false,
    entity = nil,
    position = nil,       -- {x, y} - house center position
    interior_pos = nil,   -- {x, y} - spawn point inside the house
    show_prompt = false,   -- should we show the E prompt?
    prompt_text = "",      -- text to display
    player_inside = false, -- is local player inside the house? (set dynamically by zone check)
}

-- Configuration
local INTERIOR_OFFSET_X = 0
local INTERIOR_OFFSET_Y = -20  -- Inside the house (for spawn point)

-- Zone definitions for interior areas (relative to house center/spawn point)
-- House PNG is 160x80 with offset -80,-60, so house spans:
--   x: spawn_x - 80 to spawn_x + 80
--   y: spawn_y - 60 to spawn_y + 20
-- The floor/walkable area needs to account for player height
-- Player transform Y is at their feet, which sits on the floor
-- This is where players can deposit items and access base storage
local ZONES = {
    -- Main interior zone (entire house floor area)
    inventory = {
        x_min = -75,   -- Slightly inset from house walls
        x_max = 75,
        y_min = -20,   -- Upper part of walkable floor (can jump a bit)
        y_max = 30,    -- Extended lower bound to catch standing player
    },
}

-- Track current interaction state (so we don't recalculate in check_interaction)
local current_action = nil
local current_zone = nil  -- "inventory" or nil

-- Cooldown to prevent rapid interactions
local last_interact_frame = 0
local INTERACT_COOLDOWN_FRAMES = 60  -- 1 second at 60fps

-- ============================================================================
-- GIVE KAMMI TO PLAYER
-- ============================================================================

-- Find an empty ITEM slot in the quick inventory (slots 4-7 only)
-- Kammi is an item, not a wand, so it should only go in item slots
-- Returns slot number or nil if item slots are full
local function find_empty_item_slot(player_entity)
    local used_slots = {}
    
    local children = EntityGetAllChildren(player_entity) or {}
    for _, child in ipairs(children) do
        if EntityGetName(child) == "inventory_quick" then
            local items = EntityGetAllChildren(child) or {}
            for _, item in ipairs(items) do
                local item_comp = EntityGetFirstComponentIncludingDisabled(item, "ItemComponent")
                if item_comp then
                    local slot_x, slot_y = ComponentGetValue2(item_comp, "inventory_slot")
                    used_slots[slot_x] = true
                end
            end
            break
        end
    end
    
    -- Quick inventory: slots 0-3 are for WANDS, slots 4-7 are for ITEMS
    -- Kammi is an item, so ONLY check item slots (4-7)
    for slot = 4, 7 do
        if not used_slots[slot] then
            return slot
        end
    end
    
    return nil  -- No empty item slot
end

-- Give a Kammi item to the player
-- is_relocation: if true, this Kammi is for relocating an existing base
-- Returns true if successful, false if inventory is full or error
function kammi_house.give_to_player(player_entity, is_relocation)
    local x, y = EntityGetTransform(player_entity)
    
    -- Check for empty ITEM slot FIRST (Kammi goes in item slots 4-7, not wand slots 0-3)
    local empty_slot = find_empty_item_slot(player_entity)
    if not empty_slot then
        GamePrint("Inventory full! Cannot receive Kammi.")
        print("[Survival] Cannot give Kammi - inventory full")
        return false
    end
    
    -- Load our INDESTRUCTIBLE Kammi item for Survival Mode
    -- This version spawns a house made of survival_wood_indestructible material
    local kammi = EntityLoad("mods/quant.ew/files/system/survival/entities/safe_haven_indestructible.xml", x, y)
    
    if kammi and kammi ~= 0 then
        -- Tag it so we can track when it's used
        EntityAddTag(kammi, "survival_kammi")
        
        -- Tag relocation Kammis specially so we can identify them
        if is_relocation then
            EntityAddTag(kammi, "survival_kammi_relocation")
        end
        
        -- Put it in player's inventory
        local children = EntityGetAllChildren(player_entity) or {}
        for _, child in ipairs(children) do
            if EntityGetName(child) == "inventory_quick" then
                EntityAddChild(child, kammi)
                
                local item_comp = EntityGetFirstComponentIncludingDisabled(kammi, "ItemComponent")
                if item_comp then
                    ComponentSetValue2(item_comp, "inventory_slot", empty_slot, 0)
                    ComponentSetValue2(item_comp, "has_been_picked_by_player", true)
                end
                
                EntitySetComponentsWithTagEnabled(kammi, "enabled_in_world", false)
                EntitySetComponentsWithTagEnabled(kammi, "enabled_in_hand", false)
                EntitySetComponentsWithTagEnabled(kammi, "enabled_in_inventory", true)
                
                -- Track this Kammi so we know when it's used
                kammi_house.track_kammi(kammi, is_relocation)
                
                print("[Survival] Kammi given to player in slot " .. empty_slot .. " (relocation: " .. tostring(is_relocation or false) .. ")")
                if is_relocation then
                    GamePrint("Throw the Kammi to relocate your base!")
                else
                    GamePrint("You received the Kammi house!")
                    GamePrint("Throw it to place your base!")
                end
                return true
            end
        end
    end
    
    print("[Survival] ERROR: Failed to load Kammi entity")
    GamePrint("Error: Could not give Kammi item")
    return false
end

-- ============================================================================
-- HOUSE PLACEMENT DETECTION
-- ============================================================================

-- Track ALL Kammi items given to the player (supports multiple relocation Kammis)
-- Format: { [entity_id] = { last_pos = {x, y}, is_relocation = bool } }
local tracked_kammis = {}

function kammi_house.track_kammi(entity_id, is_relocation)
    tracked_kammis[entity_id] = {
        last_pos = nil,
        is_relocation = is_relocation or false,
    }
    print("[Survival] Tracking Kammi entity: " .. tostring(entity_id) .. " (relocation: " .. tostring(is_relocation or false) .. ")")
end

-- Try to load persisted house location from globals (survives save/reload)
function kammi_house.try_load_persisted_house()
    if house_state.placed then
        return true  -- Already have a house
    end
    
    local placed = GlobalsGetValue("survival_house_placed", "0")
    if placed == "1" then
        local x_str = GlobalsGetValue("survival_house_x", "")
        local y_str = GlobalsGetValue("survival_house_y", "")
        
        if x_str ~= "" and y_str ~= "" then
            local x = tonumber(x_str)
            local y = tonumber(y_str)
            
            if x and y then
                print("[Survival] Loading persisted house location: " .. x .. ", " .. y)
                
                -- Set up house state without calling register_house (to avoid re-persisting)
                house_state.placed = true
                house_state.position = { x = x, y = y }
                house_state.interior_pos = { 
                    x = x + INTERIOR_OFFSET_X, 
                    y = y + INTERIOR_OFFSET_Y 
                }
                
                -- Notify the survival system
                CrossCall("survival_house_placed", x, y)
                
                GamePrint("Base location restored!")
                return true
            end
        end
    end
    
    return false
end

-- Called each frame to detect when a Kammi house has been spawned
function kammi_house.check_for_placed_house()
    -- Check ALL tracked Kammis (supports multiple relocation Kammis)
    local to_remove = {}
    
    for entity_id, kammi_data in pairs(tracked_kammis) do
        if EntityGetIsAlive(entity_id) then
            -- Still alive, update last known position
            local x, y = EntityGetTransform(entity_id)
            if x and y then
                kammi_data.last_pos = { x = x, y = y }
            end
        else
            -- Kammi was used/destroyed
            if kammi_data.last_pos then
                if kammi_data.is_relocation then
                    -- Relocation Kammi - relocate the base!
                    print("[Survival] Relocation Kammi used at " .. kammi_data.last_pos.x .. ", " .. kammi_data.last_pos.y)
                    kammi_house.relocate_base(kammi_data.last_pos.x, kammi_data.last_pos.y)
                elseif not house_state.placed then
                    -- Initial placement Kammi - register the house
                    print("[Survival] Kammi used at " .. kammi_data.last_pos.x .. ", " .. kammi_data.last_pos.y)
                    kammi_house.register_house(kammi_data.last_pos.x, kammi_data.last_pos.y, nil)
                end
            end
            -- Mark for removal (can't modify table while iterating)
            table.insert(to_remove, entity_id)
        end
    end
    
    -- Remove used Kammis from tracking
    for _, entity_id in ipairs(to_remove) do
        tracked_kammis[entity_id] = nil
    end
    
    if house_state.placed then
        return  -- Already have a house
    end
    
    -- Method 0: Try to load persisted house location first
    if kammi_house.try_load_persisted_house() then
        return
    end
    
    -- Method 2: Look for furniture_bed which is spawned inside the Kammi house
    -- This catches houses placed by any player or existing houses
    local beds = EntityGetWithTag("furniture_bed") or {}
    if #beds == 0 then
        -- Also try looking for the bed entity by checking props near spawn
        beds = EntityGetWithTag("prop") or {}
    end
    
    for _, bed in ipairs(beds) do
        local name = EntityGetName(bed)
        if name and string.find(name, "bed") then
            local bx, by = EntityGetTransform(bed)
            if bx and by then
                -- Found a bed, house is nearby (bed is offset from house center)
                local house_x = bx + 36  -- Bed is spawned at pos_x - 36
                local house_y = by + 8   -- Bed is spawned at pos_y - 8
                kammi_house.register_house(house_x, house_y, nil)
                return
            end
        end
    end
end

function kammi_house.register_house(x, y, entity)
    print("[Survival] House detected at " .. x .. ", " .. y)
    
    house_state.placed = true
    house_state.entity = entity
    house_state.position = { x = x, y = y }
    
    -- Set spawn point inside the house (center, slightly above ground)
    house_state.interior_pos = { 
        x = x + INTERIOR_OFFSET_X, 
        y = y + INTERIOR_OFFSET_Y 
    }
    
    print("[Survival] Spawn point: " .. house_state.interior_pos.x .. ", " .. house_state.interior_pos.y)
    
    -- Add our survival tag (if entity exists)
    if entity and entity ~= 0 then
        EntityAddTag(entity, "survival_house")
    end
    
    -- Persist the house location so it survives save/reload
    GlobalsSetValue("survival_house_x", tostring(x))
    GlobalsSetValue("survival_house_y", tostring(y))
    GlobalsSetValue("survival_house_placed", "1")
    print("[Survival] House location persisted to globals")
    
    -- Notify the survival system (this will print the message)
    CrossCall("survival_house_placed", x, y)
    
    -- Sync to network
    rpc.house_registered(x, y)
end

-- Relocate the base to a new location (called when relocation Kammi is used)
function kammi_house.relocate_base(x, y)
    print("[Survival] Relocating base from " .. 
          (house_state.position and (house_state.position.x .. ", " .. house_state.position.y) or "nil") ..
          " to " .. x .. ", " .. y)
    
    -- Store old position for reference
    local old_pos = house_state.position
    
    -- Update house state to new location
    house_state.position = { x = x, y = y }
    house_state.interior_pos = { 
        x = x + INTERIOR_OFFSET_X, 
        y = y + INTERIOR_OFFSET_Y 
    }
    house_state.entity = nil  -- New house entity will be detected if needed
    
    print("[Survival] New spawn point: " .. house_state.interior_pos.x .. ", " .. house_state.interior_pos.y)
    
    -- Persist the new house location
    GlobalsSetValue("survival_house_x", tostring(x))
    GlobalsSetValue("survival_house_y", tostring(y))
    print("[Survival] New house location persisted to globals")
    
    -- Notify the survival system about the relocation
    CrossCall("survival_base_relocated", x, y, old_pos and old_pos.x or 0, old_pos and old_pos.y or 0)
    
    -- Sync to network
    rpc.base_relocated(x, y)
    
    GamePrint("Base relocated!")
end

-- ============================================================================
-- ZONE DETECTION HELPERS
-- ============================================================================

-- Check if a point is within a zone (relative coordinates)
local function point_in_zone(rel_x, rel_y, zone)
    return rel_x >= zone.x_min and rel_x <= zone.x_max and
           rel_y >= zone.y_min and rel_y <= zone.y_max
end

-- Get which interior zone the player is in (if any)
-- Returns: "inventory" or nil
local function get_player_interior_zone(px, py)
    if not house_state.position then return nil end
    
    -- Calculate position relative to house center
    local rel_x = px - house_state.position.x
    local rel_y = py - house_state.position.y
    
    -- Check if in inventory zone (entire house interior)
    if point_in_zone(rel_x, rel_y, ZONES.inventory) then
        return "inventory"
    end
    
    return nil
end

-- ============================================================================
-- VANILLA ITEM PRIORITY CHECK
-- ============================================================================

-- Find the distance to the closest vanilla pickable item
-- This is used to determine if we should show our prompt or let vanilla handle it
local function get_closest_vanilla_item_distance(player_x, player_y)
    local closest_dist = 9999
    local search_radius = 50  -- Same as vanilla pickup range
    
    -- Check physics items (potions, wands, etc)
    local items = EntityGetInRadiusWithTag(player_x, player_y, search_radius, "item_physics") or {}
    for _, item in ipairs(items) do
        -- Check if it's actually pickable
        local item_comp = EntityGetFirstComponentIncludingDisabled(item, "ItemComponent")
        if item_comp then
            local is_pickable = ComponentGetValue2(item_comp, "is_pickable")
            if is_pickable then
                local ix, iy = EntityGetTransform(item)
                if ix and iy then
                    local dist = math.sqrt((player_x - ix)^2 + (player_y - iy)^2)
                    if dist < closest_dist then
                        closest_dist = dist
                    end
                end
            end
        end
    end
    
    -- Check wands
    local wands = EntityGetInRadiusWithTag(player_x, player_y, search_radius, "wand") or {}
    for _, wand in ipairs(wands) do
        -- Check if in world (has physics)
        local physics = EntityGetComponent(wand, "PhysicsBodyComponent")
        if physics then
            local wx, wy = EntityGetTransform(wand)
            if wx and wy then
                local dist = math.sqrt((player_x - wx)^2 + (player_y - wy)^2)
                if dist < closest_dist then
                    closest_dist = dist
                end
            end
        end
    end
    
    -- Check spell cards on ground
    local spells = EntityGetInRadiusWithTag(player_x, player_y, search_radius, "card_action") or {}
    for _, spell in ipairs(spells) do
        -- Check if in world (has SimplePhysicsComponent)
        local physics = EntityGetComponent(spell, "SimplePhysicsComponent")
        if physics then
            local sx, sy = EntityGetTransform(spell)
            if sx and sy then
                local dist = math.sqrt((player_x - sx)^2 + (player_y - sy)^2)
                if dist < closest_dist then
                    closest_dist = dist
                end
            end
        end
    end
    
    return closest_dist
end

-- ============================================================================
-- INVENTORY ZONE SYSTEM
-- ============================================================================

-- Debug logging (set to false to disable)
local DEBUG_ZONES = false
local debug_frame_counter = 0

function kammi_house.check_proximity_and_prompt()
    house_state.show_prompt = false
    house_state.prompt_text = ""
    current_action = nil
    current_zone = nil
    house_state.player_inside = false  -- Reset, will be set if in zone
    
    if not house_state.placed or not house_state.position then
        return false, nil
    end
    
    if ctx.my_player == nil or ctx.my_player.entity == nil then
        return false, nil
    end
    
    local px, py = EntityGetTransform(ctx.my_player.entity)
    if not px or not py then
        return false, nil
    end
    
    -- Check which interior zone the player is in (if any)
    local zone = get_player_interior_zone(px, py)
    current_zone = zone
    
    -- Debug logging every 60 frames (once per second)
    debug_frame_counter = debug_frame_counter + 1
    if DEBUG_ZONES and debug_frame_counter >= 60 then
        debug_frame_counter = 0
        local rel_x = px - house_state.position.x
        local rel_y = py - house_state.position.y
        print("[Survival] DEBUG: Player rel=" .. math.floor(rel_x) .. "," .. math.floor(rel_y) ..
              " zone=" .. tostring(zone) .. " show_prompt=" .. tostring(house_state.show_prompt))
    end
    
    if zone == "inventory" then
        -- Player is inside the house
        house_state.player_inside = true
        house_state.show_prompt = true
        house_state.prompt_text = "[ E ] Open Base"
        current_action = "inventory"
        return true, "inventory"
    end
    
    return false, nil
end

-- Returns true if E key was pressed AND we handled it (inventory)
function kammi_house.check_interaction()
    if not house_state.placed or not house_state.position then
        return false
    end
    
    if ctx.my_player == nil or ctx.my_player.entity == nil then
        return false
    end
    
    -- Only handle if we have an action available (player is in inventory zone)
    if not current_action then
        return false
    end
    
    -- Check cooldown to prevent rapid actions
    local current_frame = GameGetFrameNum()
    if current_frame - last_interact_frame < INTERACT_COOLDOWN_FRAMES then
        return false
    end
    
    -- Check for E key press using multiple methods
    -- Key code 18 = E in Noita's InputIsKeyDown
    local e_pressed = InputIsKeyJustDown(18)
    
    -- Also check using the interact binding from controls
    if not e_pressed then
        local controls = EntityGetFirstComponentIncludingDisabled(ctx.my_player.entity, "ControlsComponent")
        if controls then
            e_pressed = ComponentGetValue2(controls, "mButtonDownInteract")
        end
    end
    
    if not e_pressed then
        return false
    end
    
    print("[Survival] E key pressed! current_action: " .. tostring(current_action))
    
    -- Handle inventory action
    if current_action == "inventory" then
        print("[Survival] Opening base inventory...")
        -- Open base storage UI directly (CrossCall doesn't return values in EW)
        if base_storage_ref then
            base_storage_ref.open()
        end
        last_interact_frame = current_frame
        return true
    end
    
    return false
end

function kammi_house.render_prompt()
    if not house_state.show_prompt or house_state.prompt_text == "" then
        return
    end
    
    -- Create GUI if needed
    if gui == nil then
        gui = GuiCreate()
    end
    
    GuiStartFrame(gui)
    
    local screen_w, screen_h = GuiGetScreenDimensions(gui)
    local text = house_state.prompt_text
    local text_w, text_h = GuiGetTextDimensions(gui, text)
    
    -- Position at bottom center of screen (like vanilla pickup prompts)
    local x = (screen_w - text_w) / 2
    local y = screen_h - 30
    
    -- Draw a semi-transparent background (NonInteractive so it doesn't block mouse clicks)
    GuiZSetForNextWidget(gui, -50)
    GuiOptionsAddForNextWidget(gui, 2)  -- GUI_OPTION.NonInteractive
    GuiImageNinePiece(gui, 9000, x - 5, y - 3, text_w + 10, text_h + 6, 1, 
        "data/ui_gfx/decorations/9piece0_gray.png", "data/ui_gfx/decorations/9piece0_gray.png")
    
    -- Draw the text (NonInteractive so it doesn't block mouse clicks)
    GuiZSetForNextWidget(gui, -51)
    GuiOptionsAddForNextWidget(gui, 2)  -- GUI_OPTION.NonInteractive
    GuiText(gui, x, y, text)
end

-- ============================================================================
-- SPAWN POINT
-- ============================================================================

function kammi_house.get_spawn_point()
    if house_state.placed and house_state.interior_pos then
        return house_state.interior_pos
    end
    return nil
end

function kammi_house.is_placed()
    return house_state.placed
end

function kammi_house.get_position()
    return house_state.position
end

function kammi_house.get_zones()
    return ZONES
end

function kammi_house.is_player_inside()
    return house_state.player_inside
end

function kammi_house.get_current_zone()
    return current_zone
end

function kammi_house.set_player_inside(inside)
    house_state.player_inside = inside
    print("[Survival] Player inside state set to: " .. tostring(inside))
end

-- ============================================================================
-- RPC FUNCTIONS
-- ============================================================================

rpc.opts_reliable()
rpc.opts_everywhere()
function rpc.house_registered(x, y)
    if ctx.rpc_peer_id ~= ctx.my_id then
        -- Another player's house was placed
        house_state.placed = true
        house_state.position = { x = x, y = y }
        house_state.interior_pos = { 
            x = x + INTERIOR_OFFSET_X, 
            y = y + INTERIOR_OFFSET_Y 
        }
        
        GamePrint("Base established by " .. (ctx.rpc_player_data.name or "host"))
    end
end

function rpc.base_relocated(x, y)
    if ctx.rpc_peer_id ~= ctx.my_id then
        -- Another player relocated the base
        local old_pos = house_state.position
        
        house_state.position = { x = x, y = y }
        house_state.interior_pos = { 
            x = x + INTERIOR_OFFSET_X, 
            y = y + INTERIOR_OFFSET_Y 
        }
        
        -- Persist the new location for this client too
        GlobalsSetValue("survival_house_x", tostring(x))
        GlobalsSetValue("survival_house_y", tostring(y))
        
        -- Notify survival system
        CrossCall("survival_base_relocated", x, y, old_pos and old_pos.x or 0, old_pos and old_pos.y or 0)
        
        GamePrint("Base relocated by " .. (ctx.rpc_player_data.name or "teammate"))
    end
end

-- ============================================================================
-- CROSS-CALL REGISTRATION
-- ============================================================================

util.add_cross_call("survival_get_spawn_point", kammi_house.get_spawn_point)
util.add_cross_call("survival_is_house_placed", kammi_house.is_placed)
util.add_cross_call("survival_get_house_position", kammi_house.get_position)
util.add_cross_call("survival_get_house_zones", kammi_house.get_zones)

return kammi_house
