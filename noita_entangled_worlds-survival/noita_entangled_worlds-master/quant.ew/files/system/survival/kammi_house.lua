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
    exterior_pos = nil,   -- {x, y} - where players teleport when exiting (entrance)
    interior_pos = nil,   -- {x, y} - where players teleport when entering (inside)
    player_inside = false, -- is local player inside the house?
    show_prompt = false,   -- should we show the E prompt?
    prompt_text = "",      -- text to display
}

-- Configuration
local INTERACT_RADIUS = 80  -- Increased for better coverage of house area
local INTERIOR_OFFSET_X = 0
local INTERIOR_OFFSET_Y = -20  -- Inside the house (much higher to avoid floor)
local EXTERIOR_OFFSET_X = 80   -- Outside the house entrance (further right)
local EXTERIOR_OFFSET_Y = -30  -- Higher to avoid spawning in rock

-- Zone definitions for interior areas (relative to house center)
-- Based on the Kammi house structure:
-- - Center area (red zone): Exit Base prompt
-- - Left wing (blue zone): Inventory access
-- - Right wing (blue zone): Inventory access
local ZONES = {
    -- Exit zone (center of house interior)
    exit = {
        x_min = -25,
        x_max = 25,
        y_min = -50,
        y_max = 10,
    },
    -- Left inventory zone (left wing)
    inventory_left = {
        x_min = -70,
        x_max = -25,
        y_min = -50,
        y_max = 10,
    },
    -- Right inventory zone (right wing)
    inventory_right = {
        x_min = 25,
        x_max = 70,
        y_min = -50,
        y_max = 10,
    },
}

-- Track current interaction state (so we don't recalculate in check_interaction)
local current_action = nil
local current_zone = nil  -- "exit", "inventory_left", "inventory_right", or nil

-- Cooldown to prevent rapid teleporting
local last_teleport_frame = 0
local TELEPORT_COOLDOWN_FRAMES = 90  -- 1.5 seconds at 60fps

-- ============================================================================
-- GIVE KAMMI TO PLAYER
-- ============================================================================

function kammi_house.give_to_player(player_entity)
    local x, y = EntityGetTransform(player_entity)
    
    -- Load our INDESTRUCTIBLE Kammi item for Survival Mode
    -- This version spawns a house made of survival_wood_indestructible material
    local kammi = EntityLoad("mods/quant.ew/files/system/survival/entities/safe_haven_indestructible.xml", x, y)
    
    if kammi and kammi ~= 0 then
        -- Tag it so we can track when it's used
        EntityAddTag(kammi, "survival_kammi")
        
        -- Put it in player's inventory
        local children = EntityGetAllChildren(player_entity) or {}
        for _, child in ipairs(children) do
            if EntityGetName(child) == "inventory_quick" then
                EntityAddChild(child, kammi)
                
                local item_comp = EntityGetFirstComponentIncludingDisabled(kammi, "ItemComponent")
                if item_comp then
                    ComponentSetValue2(item_comp, "inventory_slot", 3, 0)
                    ComponentSetValue2(item_comp, "has_been_picked_by_player", true)
                end
                
                EntitySetComponentsWithTagEnabled(kammi, "enabled_in_world", false)
                EntitySetComponentsWithTagEnabled(kammi, "enabled_in_hand", false)
                EntitySetComponentsWithTagEnabled(kammi, "enabled_in_inventory", true)
                
                -- Track this Kammi so we know when it's used
                kammi_house.track_kammi(kammi)
                
                print("[Survival] Kammi given to player")
                GamePrint("You received the Kammi house!")
                GamePrint("Throw it to place your base!")
                break
            end
        end
    else
        print("[Survival] ERROR: Failed to load Kammi entity")
        GamePrint("Error: Could not give Kammi item")
    end
end

-- ============================================================================
-- HOUSE PLACEMENT DETECTION
-- ============================================================================

-- Track the Kammi item we gave to the player
local tracked_kammi_entity = nil
local tracked_kammi_last_pos = nil

function kammi_house.track_kammi(entity_id)
    tracked_kammi_entity = entity_id
    print("[Survival] Tracking Kammi entity: " .. tostring(entity_id))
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
                house_state.exterior_pos = { 
                    x = x + EXTERIOR_OFFSET_X, 
                    y = y + EXTERIOR_OFFSET_Y 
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
    if house_state.placed then
        return  -- Already have a house
    end
    
    -- Method 0: Try to load persisted house location first
    if kammi_house.try_load_persisted_house() then
        return
    end
    
    -- Method 1: Track our given Kammi item
    if tracked_kammi_entity then
        if EntityGetIsAlive(tracked_kammi_entity) then
            -- Still alive, update last known position
            local x, y = EntityGetTransform(tracked_kammi_entity)
            if x and y then
                tracked_kammi_last_pos = { x = x, y = y }
            end
        else
            -- Kammi was used/destroyed - house should be at last known position
            if tracked_kammi_last_pos then
                print("[Survival] Kammi used at " .. tracked_kammi_last_pos.x .. ", " .. tracked_kammi_last_pos.y)
                kammi_house.register_house(tracked_kammi_last_pos.x, tracked_kammi_last_pos.y, nil)
                tracked_kammi_entity = nil
                tracked_kammi_last_pos = nil
                return
            end
        end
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
    
    -- Set teleport positions relative to house
    -- Interior is inside the house (center, slightly above ground)
    house_state.interior_pos = { 
        x = x + INTERIOR_OFFSET_X, 
        y = y + INTERIOR_OFFSET_Y 
    }
    -- Exterior is outside the house entrance (to the right)
    house_state.exterior_pos = { 
        x = x + EXTERIOR_OFFSET_X, 
        y = y + EXTERIOR_OFFSET_Y 
    }
    
    print("[Survival] Interior pos: " .. house_state.interior_pos.x .. ", " .. house_state.interior_pos.y)
    print("[Survival] Exterior pos: " .. house_state.exterior_pos.x .. ", " .. house_state.exterior_pos.y)
    
    -- Add our survival tag (if entity exists)
    if entity and entity ~= 0 then
        EntityAddTag(entity, "survival_house")
    end
    
    -- Persist the house location so it survives save/reload
    GlobalsSetValue("survival_house_x", tostring(x))
    GlobalsSetValue("survival_house_y", tostring(y))
    GlobalsSetValue("survival_house_placed", "1")
    print("[Survival] House location persisted to globals")
    
    -- Notify the survival system
    CrossCall("survival_house_placed", x, y)
    
    -- Sync to network
    rpc.house_registered(x, y)
    
    GamePrint("Base established! Press E near the house to enter/exit.")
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
-- Returns: zone_name ("exit", "inventory_left", "inventory_right") or nil
local function get_player_interior_zone(px, py)
    if not house_state.position then return nil end
    
    -- Calculate position relative to house center
    local rel_x = px - house_state.position.x
    local rel_y = py - house_state.position.y
    
    -- Check each zone
    if point_in_zone(rel_x, rel_y, ZONES.exit) then
        return "exit"
    elseif point_in_zone(rel_x, rel_y, ZONES.inventory_left) then
        return "inventory_left"
    elseif point_in_zone(rel_x, rel_y, ZONES.inventory_right) then
        return "inventory_right"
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
-- ENTER/EXIT SYSTEM
-- ============================================================================

function kammi_house.check_proximity_and_prompt()
    house_state.show_prompt = false
    house_state.prompt_text = ""
    current_action = nil
    current_zone = nil
    
    if not house_state.placed or not house_state.position then
        return false, nil
    end
    
    if ctx.my_player == nil or ctx.my_player.entity == nil then
        return false, nil
    end
    
    local px, py = EntityGetTransform(ctx.my_player.entity)
    
    -- Calculate distances to interior (inside) and exterior (outside) positions
    local dist_to_interior = math.sqrt(
        (px - house_state.interior_pos.x)^2 + 
        (py - house_state.interior_pos.y)^2
    )
    
    local dist_to_exterior = math.sqrt(
        (px - house_state.exterior_pos.x)^2 + 
        (py - house_state.exterior_pos.y)^2
    )
    
    -- Determine if player is inside or outside based on which teleport point they're closer to
    local is_inside = dist_to_interior < dist_to_exterior
    
    -- Update the player_inside state based on actual position
    house_state.player_inside = is_inside
    
    -- Check if there's a vanilla pickable item closer than our interaction point
    local vanilla_dist = get_closest_vanilla_item_distance(px, py)
    
    if is_inside then
        -- Player is inside - check which zone they're in
        local zone = get_player_interior_zone(px, py)
        current_zone = zone
        
        if zone == "exit" then
            -- For exit, compare against distance to interior point
            if vanilla_dist < dist_to_interior then
                -- Vanilla item is closer, don't show our prompt
                return false, nil
            end
            house_state.show_prompt = true
            house_state.prompt_text = "[ E ] Exit Base"
            current_action = "exit"
            return true, "exit"
        elseif zone == "inventory_left" or zone == "inventory_right" then
            -- For inventory zones, use a fixed interaction distance
            local inventory_interact_dist = 40  -- Approximate distance to zone center
            if vanilla_dist < inventory_interact_dist then
                -- Vanilla item is closer, don't show our prompt
                return false, nil
            end
            house_state.show_prompt = true
            house_state.prompt_text = "[ E ] View Inventory"
            current_action = "inventory"
            return true, "inventory"
        end
    else
        -- Player is outside, offer enter option if near exterior point
        if dist_to_exterior < INTERACT_RADIUS then
            -- Check if vanilla item is closer than our exterior interaction point
            if vanilla_dist < dist_to_exterior then
                -- Vanilla item is closer, don't show our prompt
                return false, nil
            end
            house_state.show_prompt = true
            house_state.prompt_text = "[ E ] Enter Base"
            current_action = "enter"
            return true, "enter"
        end
    end
    
    return false, nil
end

-- Returns true if E key was pressed AND we handled it (teleport or inventory)
function kammi_house.check_interaction()
    if not house_state.placed or not house_state.position then
        return false
    end
    
    if ctx.my_player == nil or ctx.my_player.entity == nil then
        return false
    end
    
    -- Only handle if we have an action available (player is near house)
    if not current_action then
        return false
    end
    
    -- Check cooldown to prevent rapid actions
    local current_frame = GameGetFrameNum()
    if current_frame - last_teleport_frame < TELEPORT_COOLDOWN_FRAMES then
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
    
    -- Use the cached action from check_proximity_and_prompt
    if current_action == "enter" then
        print("[Survival] Entering house...")
        kammi_house.enter_house()
        last_teleport_frame = current_frame
        return true
    elseif current_action == "exit" then
        print("[Survival] Exiting house...")
        kammi_house.exit_house()
        last_teleport_frame = current_frame
        return true
    elseif current_action == "inventory" then
        print("[Survival] Opening base inventory...")
        -- Open base storage UI directly (CrossCall doesn't return values in EW)
        if base_storage_ref then
            base_storage_ref.open()
        end
        last_teleport_frame = current_frame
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
    
    -- Draw a semi-transparent background
    GuiZSetForNextWidget(gui, -50)
    GuiImageNinePiece(gui, 9000, x - 5, y - 3, text_w + 10, text_h + 6, 1, 
        "data/ui_gfx/decorations/9piece0_gray.png", "data/ui_gfx/decorations/9piece0_gray.png")
    
    -- Draw the text
    GuiZSetForNextWidget(gui, -51)
    GuiText(gui, x, y, text)
end

function kammi_house.enter_house()
    if not house_state.interior_pos then 
        print("[Survival] ERROR: No interior position set!")
        return 
    end
    
    local player = ctx.my_player.entity
    if not player or player == 0 then
        print("[Survival] ERROR: No player entity!")
        return
    end
    
    local old_x, old_y = EntityGetTransform(player)
    print("[Survival] Teleporting player from " .. old_x .. ", " .. old_y .. " to " .. house_state.interior_pos.x .. ", " .. house_state.interior_pos.y)
    
    EntitySetTransform(player, house_state.interior_pos.x, house_state.interior_pos.y)
    
    -- Reset velocity so player doesn't continue moving
    local char_data = EntityGetFirstComponentIncludingDisabled(player, "CharacterDataComponent")
    if char_data then
        ComponentSetValue2(char_data, "mVelocity", 0, 0)
    end
    
    house_state.player_inside = true
    
    GamePrint("Entered base. Press E to exit.")
    
    -- Sync to others
    rpc.player_entered_house(ctx.my_id)
end

function kammi_house.exit_house()
    if not house_state.exterior_pos then 
        print("[Survival] ERROR: No exterior position set!")
        return 
    end
    
    local player = ctx.my_player.entity
    if not player or player == 0 then
        print("[Survival] ERROR: No player entity!")
        return
    end
    
    local old_x, old_y = EntityGetTransform(player)
    print("[Survival] Teleporting player from " .. old_x .. ", " .. old_y .. " to " .. house_state.exterior_pos.x .. ", " .. house_state.exterior_pos.y)
    
    EntitySetTransform(player, house_state.exterior_pos.x, house_state.exterior_pos.y)
    
    -- Reset velocity so player doesn't continue moving
    local char_data = EntityGetFirstComponentIncludingDisabled(player, "CharacterDataComponent")
    if char_data then
        ComponentSetValue2(char_data, "mVelocity", 0, 0)
    end
    
    house_state.player_inside = false
    
    GamePrint("Exited base.")
    
    -- Sync to others
    rpc.player_exited_house(ctx.my_id)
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
-- WORLD UPDATE HOOK (kept for compatibility, but survival.lua calls individual functions)
-- ============================================================================

function kammi_house.on_world_update()
    -- Check if house has been placed
    kammi_house.check_for_placed_house()
    
    -- Check proximity and update prompt state
    kammi_house.check_proximity_and_prompt()
    
    -- Check for enter/exit interaction (E key)
    kammi_house.check_interaction()
    
    -- Render the interaction prompt if near house
    kammi_house.render_prompt()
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
        house_state.exterior_pos = { 
            x = x + EXTERIOR_OFFSET_X, 
            y = y + EXTERIOR_OFFSET_Y 
        }
        
        GamePrint("Base established by " .. (ctx.rpc_player_data.name or "host"))
    end
end

rpc.opts_everywhere()
function rpc.player_entered_house(peer_id)
    if peer_id ~= ctx.my_id then
        local player_data = ctx.players[peer_id]
        if player_data then
            GamePrint((player_data.name or "Player") .. " entered the base")
        end
    end
end

rpc.opts_everywhere()
function rpc.player_exited_house(peer_id)
    if peer_id ~= ctx.my_id then
        local player_data = ctx.players[peer_id]
        if player_data then
            GamePrint((player_data.name or "Player") .. " exited the base")
        end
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
