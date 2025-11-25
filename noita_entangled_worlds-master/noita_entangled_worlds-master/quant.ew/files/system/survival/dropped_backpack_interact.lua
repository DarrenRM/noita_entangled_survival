-- Dropped Backpack Interaction Script
-- Called when player interacts with a dropped backpack

local entity_id = GetUpdatedEntityID()
local player_id = nil

-- Get the player who interacted
function interacting(entity_who_interacted, entity_interacted, interactable_name)
    player_id = entity_who_interacted
    
    -- Call the survival system to open the dropped backpack UI
    local open_fn = CrossCall("survival_open_dropped_backpack")
    if open_fn then
        open_fn(entity_id)
    else
        -- Fallback: print message
        GamePrint("Interact with dropped backpack (survival system not loaded)")
    end
end

