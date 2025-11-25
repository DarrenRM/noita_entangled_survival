-- Kammi House System for Survival Mode
-- Handles giving the Kammi item to host and managing house placement

local rpc = net.new_rpc_namespace()

local kammi_house = {}

-- House configuration
local HOUSE_WIDTH = 80
local HOUSE_HEIGHT = 60
local DOOR_WIDTH = 16
local DOOR_HEIGHT = 24

-- Door state
local door_state = {
    is_open = false,
    door_entity = nil,
}

-- ============================================================================
-- GIVE KAMMI TO PLAYER
-- ============================================================================

function kammi_house.give_to_player(player_entity)
    local x, y = EntityGetTransform(player_entity)
    
    -- Load the custom survival Kammi item
    -- For now, use the regular Kammi and we'll replace it with custom later
    local kammi = EntityLoad("data/entities/items/pickup/yourshop/yourshop_yourkammi.xml", x, y)
    
    if kammi and kammi ~= 0 then
        -- Add our custom tag so we can detect when it's used
        EntityAddTag(kammi, "survival_kammi")
        
        -- Add a lua component to hook into placement
        EntityAddComponent2(kammi, "LuaComponent", {
            script_item_picked_up = "mods/quant.ew/files/system/survival/kammi_pickup.lua",
        })
        
        -- Put it in player's inventory
        local children = EntityGetAllChildren(player_entity) or {}
        for _, child in ipairs(children) do
            if EntityGetName(child) == "inventory_quick" then
                EntityAddChild(child, kammi)
                
                local item_comp = EntityGetFirstComponentIncludingDisabled(kammi, "ItemComponent")
                if item_comp then
                    -- Put in slot 3 (after default wands)
                    ComponentSetValue2(item_comp, "inventory_slot", 3, 0)
                    ComponentSetValue2(item_comp, "has_been_picked_by_player", true)
                end
                
                EntitySetComponentsWithTagEnabled(kammi, "enabled_in_world", false)
                EntitySetComponentsWithTagEnabled(kammi, "enabled_in_hand", false)
                EntitySetComponentsWithTagEnabled(kammi, "enabled_in_inventory", true)
                
                print("[Survival] Kammi given to player")
                break
            end
        end
    else
        print("[Survival] ERROR: Failed to load Kammi entity")
        -- Fallback: just notify the player
        GamePrint("Failed to give Kammi - use console to spawn one")
    end
end

-- ============================================================================
-- HOUSE PLACEMENT
-- ============================================================================

function kammi_house.place_house(x, y)
    print("[Survival] Placing house at " .. x .. ", " .. y)
    
    -- Load the pixel scene for the house structure
    -- This creates the actual physical walls from a PNG image
    local scene_success = kammi_house.load_house_structure(x, y)
    
    if scene_success then
        -- Spawn the house entity (for tracking and door management)
        local house_entity = EntityLoad(
            "mods/quant.ew/files/system/survival/entities/survival_house.xml",
            x, y
        )
        
        if house_entity and house_entity ~= 0 then
            EntityAddTag(house_entity, "survival_house")
            
            -- Create the door
            kammi_house.create_door(x + HOUSE_WIDTH / 2 - DOOR_WIDTH / 2, y + HOUSE_HEIGHT - DOOR_HEIGHT)
        end
        
        -- Notify the survival system
        local survival_house_placed = CrossCall("survival_house_placed")
        if survival_house_placed then
            survival_house_placed(x, y)
        end
        
        -- Sync to network
        rpc.house_spawned(x, y)
        
        return true
    else
        -- Fallback: create a simple structure using materials
        kammi_house.create_simple_house(x, y)
        return true
    end
end

function kammi_house.load_house_structure(x, y)
    -- Try to load pixel scene
    -- If the PNG files don't exist yet, this will fail gracefully
    local visual_file = "mods/quant.ew/files/system/survival/scenes/house.png"
    local material_file = "mods/quant.ew/files/system/survival/scenes/house_materials.png"
    
    if ModDoesFileExist(visual_file) and ModDoesFileExist(material_file) then
        LoadPixelScene(
            material_file,  -- material map
            visual_file,    -- visual colors (can be same file)
            x, y,
            "",             -- background
            true,           -- skip_biome_checks
            true,           -- skip_edge_textures  
            nil,            -- color_to_material_table (use default)
            50              -- background_z_index
        )
        return true
    end
    
    return false
end

function kammi_house.create_simple_house(x, y)
    -- Fallback: Create house structure using Box2D or material placement
    -- This is simpler but less elegant than pixel scenes
    
    print("[Survival] Creating simple house (pixel scene not available)")
    
    -- Use GameCreateSpriteForXFrames or material painting as fallback
    -- For now, just create a marker entity
    local marker = EntityCreateNew("survival_house_marker")
    EntitySetTransform(marker, x, y)
    EntityAddTag(marker, "survival_house")
    
    -- Add a visual indicator
    EntityAddComponent2(marker, "SpriteComponent", {
        image_file = "data/buildings_gfx/alchemist_shop.png",  -- placeholder
        z_index = -10,
    })
    
    -- Notify survival system anyway
    local survival_house_placed = CrossCall("survival_house_placed")
    if survival_house_placed then
        survival_house_placed(x, y)
    end
    
    GamePrint("Base marker placed (full house requires scene files)")
end

-- ============================================================================
-- DOOR MANAGEMENT
-- ============================================================================

function kammi_house.create_door(x, y)
    -- Create door entity
    local door = EntityLoad(
        "mods/quant.ew/files/system/survival/entities/house_door.xml",
        x, y
    )
    
    if door and door ~= 0 then
        door_state.door_entity = door
        door_state.is_open = false
        EntityAddTag(door, "survival_door")
        
        print("[Survival] Door created at " .. x .. ", " .. y)
    end
    
    return door
end

function kammi_house.toggle_door()
    if not door_state.door_entity or not EntityGetIsAlive(door_state.door_entity) then
        return
    end
    
    door_state.is_open = not door_state.is_open
    
    -- Toggle door collision and sprite
    local physics = EntityGetFirstComponentIncludingDisabled(door_state.door_entity, "PhysicsBodyComponent")
    local sprite = EntityGetFirstComponentIncludingDisabled(door_state.door_entity, "SpriteComponent")
    
    if physics then
        EntitySetComponentIsEnabled(door_state.door_entity, physics, not door_state.is_open)
    end
    
    if sprite then
        if door_state.is_open then
            ComponentSetValue2(sprite, "image_file", 
                "mods/quant.ew/files/system/survival/sprites/door_open.png")
        else
            ComponentSetValue2(sprite, "image_file", 
                "mods/quant.ew/files/system/survival/sprites/door_closed.png")
        end
    end
    
    -- Sync door state
    rpc.door_toggled(door_state.is_open)
    
    local state_text = door_state.is_open and "opened" or "closed"
    GamePrint("Door " .. state_text)
end

function kammi_house.is_door_open()
    return door_state.is_open
end

-- ============================================================================
-- INTERACTION
-- ============================================================================

-- Called when player interacts with door
function kammi_house.on_door_interact(player_entity, door_entity)
    kammi_house.toggle_door()
end

-- Register cross-call for door interaction
util.add_cross_call("survival_door_interact", kammi_house.on_door_interact)

-- ============================================================================
-- RPC FUNCTIONS
-- ============================================================================

rpc.opts_reliable()
rpc.opts_everywhere()
function rpc.house_spawned(x, y)
    if ctx.rpc_peer_id ~= ctx.my_id then
        -- Another player placed the house, load it locally
        kammi_house.load_house_structure(x, y)
        print("[Survival] House synced from network")
    end
end

rpc.opts_reliable()
rpc.opts_everywhere()
function rpc.door_toggled(is_open)
    if ctx.rpc_peer_id ~= ctx.my_id then
        door_state.is_open = is_open
        
        -- Update local door visual
        if door_state.door_entity and EntityGetIsAlive(door_state.door_entity) then
            local physics = EntityGetFirstComponentIncludingDisabled(door_state.door_entity, "PhysicsBodyComponent")
            if physics then
                EntitySetComponentIsEnabled(door_state.door_entity, physics, not is_open)
            end
        end
    end
end

return kammi_house

