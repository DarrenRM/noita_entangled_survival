-- Chest Placement Script
-- Called when the chest item is thrown

local entity_id = GetUpdatedEntityID()

function throw_item(from_x, from_y, to_x, to_y)
    -- Get landing position
    local x, y = EntityGetTransform(entity_id)
    
    -- Call the survival system to place the chest
    CrossCall("survival_place_chest", x, y)
    
    -- Remove the item (it becomes a placed chest)
    EntityKill(entity_id)
end

