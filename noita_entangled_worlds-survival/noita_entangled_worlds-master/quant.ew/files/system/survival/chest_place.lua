-- Chest Placement Script
-- Called when the chest item is thrown via LuaComponent script_throw_item
--
-- NOTE: This script is attached to chest_item.xml entities.
-- Currently the storage chest feature is NOT IMPLEMENTED.
-- This file exists for future use when storage chests are added.

local entity_id = GetUpdatedEntityID()

function throw_item(from_x, from_y, to_x, to_y)
    local x, y = EntityGetTransform(entity_id)
    
    -- Call the survival system to place the chest
    CrossCall("survival_place_chest", x, y)
    
    -- Remove the item (it becomes a placed chest)
    EntityKill(entity_id)
end

