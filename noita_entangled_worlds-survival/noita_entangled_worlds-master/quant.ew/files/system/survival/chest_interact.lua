-- Storage Chest Interaction Script
-- Called when player interacts with a storage chest

local entity_id = GetUpdatedEntityID()
local player_id = nil

-- Get the player who interacted
function interacting(entity_who_interacted, entity_interacted, interactable_name)
    player_id = entity_who_interacted
    
    -- Call the survival system to open the chest UI
    CrossCall("survival_open_chest", entity_id)
end

