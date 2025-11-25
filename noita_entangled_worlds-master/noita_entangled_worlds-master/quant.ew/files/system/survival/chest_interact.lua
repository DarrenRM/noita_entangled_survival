-- Storage Chest Interaction Script
-- Called when player interacts with a storage chest

local entity_id = GetUpdatedEntityID()
local player_id = nil

-- Get the player who interacted
function interacting(entity_who_interacted, entity_interacted, interactable_name)
    player_id = entity_who_interacted
    
    -- Call the survival system to open the chest UI
    local open_fn = CrossCall("survival_open_chest")
    if open_fn then
        open_fn(entity_id)
    else
        -- Fallback: print message
        GamePrint("Interact with storage chest (survival system not loaded)")
    end
end

