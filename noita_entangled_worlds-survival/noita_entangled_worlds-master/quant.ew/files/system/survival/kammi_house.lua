-- Kammi House System for Survival Mode
-- Uses the actual Kammi item from the game to spawn the house structure
-- Players press E near the house to enter (teleport inside)
-- Players press E inside the house to exit (teleport to entrance)

local rpc = net.new_rpc_namespace()

local kammi_house = {}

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
local INTERIOR_OFFSET_Y = -10  -- Inside the house (slightly above ground, not too high)
local EXTERIOR_OFFSET_X = 60   -- Outside the house entrance
local EXTERIOR_OFFSET_Y = 0

-- Track current interaction state (so we don't recalculate in check_interaction)
local current_action = nil

-- Cooldown to prevent rapid teleporting
local last_teleport_frame = 0
local TELEPORT_COOLDOWN_FRAMES = 90  -- 1.5 seconds at 60fps

-- ============================================================================
-- GIVE KAMMI TO PLAYER
-- ============================================================================

function kammi_house.give_to_player(player_entity)
    local x, y = EntityGetTransform(player_entity)
    
    -- Load the actual Kammi item from the game (called "safe_haven" in game files)
    -- The game's Kammi is at: data/entities/items/pickup/safe_haven.xml
    local kammi = EntityLoad("data/entities/items/pickup/safe_haven.xml", x, y)
    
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

-- Called each frame to detect when a Kammi house has been spawned
function kammi_house.check_for_placed_house()
    if house_state.placed then
        return  -- Already have a house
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
    
    -- Notify the survival system
    CrossCall("survival_house_placed", x, y)
    
    -- Sync to network
    rpc.house_registered(x, y)
    
    GamePrint("Base established! Press E near the house to enter/exit.")
end

-- ============================================================================
-- ENTER/EXIT SYSTEM
-- ============================================================================

function kammi_house.check_proximity_and_prompt()
    house_state.show_prompt = false
    house_state.prompt_text = ""
    current_action = nil
    
    if not house_state.placed or not house_state.position then
        return false, nil
    end
    
    if ctx.my_player == nil or ctx.my_player.entity == nil then
        return false, nil
    end
    
    local px, py = EntityGetTransform(ctx.my_player.entity)
    
    if house_state.player_inside then
        -- Player is inside, check if near exit point (anywhere inside counts)
        local dist_to_interior = math.sqrt(
            (px - house_state.interior_pos.x)^2 + 
            (py - house_state.interior_pos.y)^2
        )
        
        if dist_to_interior < INTERACT_RADIUS then
            house_state.show_prompt = true
            house_state.prompt_text = "[ E ] Exit Base"
            current_action = "exit"
            return true, "exit"
        end
    else
        -- Player is outside, check if near house center
        local dist_to_house = math.sqrt(
            (px - house_state.position.x)^2 + 
            (py - house_state.position.y)^2
        )
        
        if dist_to_house < INTERACT_RADIUS then
            house_state.show_prompt = true
            house_state.prompt_text = "[ E ] Enter Base"
            current_action = "enter"
            return true, "enter"
        end
    end
    
    return false, nil
end

-- Returns true if E key was pressed AND we handled it (teleport)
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
    
    -- Check cooldown to prevent rapid teleporting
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

function kammi_house.is_player_inside()
    return house_state.player_inside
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

return kammi_house
