-- Kammi House System for Survival Mode
-- Uses the actual Kammi item from the game to spawn the house structure
-- Players press E near the house to enter (teleport inside)
-- Players press E inside the house to exit (teleport to entrance)

local rpc = net.new_rpc_namespace()

local kammi_house = {}

-- House state
local house_state = {
    placed = false,
    entity = nil,
    position = nil,       -- {x, y} - house center position
    exterior_pos = nil,   -- {x, y} - where players teleport when exiting (entrance)
    interior_pos = nil,   -- {x, y} - where players teleport when entering (inside)
    player_inside = false, -- is local player inside the house?
}

-- Configuration
local INTERACT_RADIUS = 50
local INTERIOR_OFFSET_X = 0
local INTERIOR_OFFSET_Y = -30  -- Inside the house (above ground level)
local EXTERIOR_OFFSET_X = 60   -- Outside the house entrance
local EXTERIOR_OFFSET_Y = 0

-- ============================================================================
-- GIVE KAMMI TO PLAYER
-- ============================================================================

function kammi_house.give_to_player(player_entity)
    local x, y = EntityGetTransform(player_entity)
    
    -- Load the actual Kammi item from the game
    -- The game's Kammi is at: data/entities/items/pickup/yourshop/yourshop_yourkammi.xml
    local kammi = EntityLoad("data/entities/items/pickup/yourshop/yourshop_yourkammi.xml", x, y)
    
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

-- Called each frame to detect when a Kammi house has been spawned
function kammi_house.check_for_placed_house()
    if house_state.placed then
        return  -- Already have a house
    end
    
    -- Look for Kammi building entities that the game spawns
    -- When Kammi is used, it spawns a building with specific tags
    local buildings = EntityGetWithTag("yourshop_house") or {}
    
    -- Also check for the teleport target that Kammi creates
    local teleport_targets = EntityGetWithTag("yourshop_teleport") or {}
    
    -- Check both
    local house_entities = {}
    for _, e in ipairs(buildings) do table.insert(house_entities, e) end
    for _, e in ipairs(teleport_targets) do table.insert(house_entities, e) end
    
    if #house_entities > 0 then
        -- Found a house!
        local house = house_entities[1]
        local hx, hy = EntityGetTransform(house)
        
        if hx and hy then
            kammi_house.register_house(hx, hy, house)
        end
    end
end

function kammi_house.register_house(x, y, entity)
    print("[Survival] House detected at " .. x .. ", " .. y)
    
    house_state.placed = true
    house_state.entity = entity
    house_state.position = { x = x, y = y }
    
    -- Set teleport positions relative to house
    house_state.interior_pos = { 
        x = x + INTERIOR_OFFSET_X, 
        y = y + INTERIOR_OFFSET_Y 
    }
    house_state.exterior_pos = { 
        x = x + EXTERIOR_OFFSET_X, 
        y = y + EXTERIOR_OFFSET_Y 
    }
    
    -- Add our survival tag
    EntityAddTag(entity, "survival_house")
    
    -- Notify the survival system
    local notify_fn = CrossCall("survival_house_placed")
    if notify_fn then
        notify_fn(x, y)
    end
    
    -- Sync to network
    rpc.house_registered(x, y)
    
    GamePrint("Base established! Press E near the house to enter/exit.")
end

-- ============================================================================
-- ENTER/EXIT SYSTEM
-- ============================================================================

function kammi_house.check_interaction()
    if not house_state.placed or not house_state.position then
        return
    end
    
    if ctx.my_player == nil or ctx.my_player.entity == nil then
        return
    end
    
    -- Check for E key press
    local interact_key = 18  -- E key
    if not InputIsKeyJustDown(interact_key) then
        return
    end
    
    local px, py = EntityGetTransform(ctx.my_player.entity)
    
    if house_state.player_inside then
        -- Player is inside, check if near exit point
        local dist_to_interior = math.sqrt(
            (px - house_state.interior_pos.x)^2 + 
            (py - house_state.interior_pos.y)^2
        )
        
        if dist_to_interior < INTERACT_RADIUS then
            kammi_house.exit_house()
        end
    else
        -- Player is outside, check if near house
        local dist_to_house = math.sqrt(
            (px - house_state.position.x)^2 + 
            (py - house_state.position.y)^2
        )
        
        if dist_to_house < INTERACT_RADIUS then
            kammi_house.enter_house()
        end
    end
end

function kammi_house.enter_house()
    if not house_state.interior_pos then return end
    
    local player = ctx.my_player.entity
    EntitySetTransform(player, house_state.interior_pos.x, house_state.interior_pos.y)
    
    house_state.player_inside = true
    
    GamePrint("Entered base. Press E to exit.")
    
    -- Sync to others
    rpc.player_entered_house(ctx.my_id)
end

function kammi_house.exit_house()
    if not house_state.exterior_pos then return end
    
    local player = ctx.my_player.entity
    EntitySetTransform(player, house_state.exterior_pos.x, house_state.exterior_pos.y)
    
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

function kammi_house.is_player_inside()
    return house_state.player_inside
end

-- ============================================================================
-- WORLD UPDATE HOOK
-- ============================================================================

function kammi_house.on_world_update()
    -- Check if house has been placed
    kammi_house.check_for_placed_house()
    
    -- Check for enter/exit interaction
    kammi_house.check_interaction()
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

return kammi_house
