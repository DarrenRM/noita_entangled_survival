-- Storage Chest Interaction Script
-- Called when player interacts with a storage chest via InteractableComponent
--
-- NOTE: This script is attached to storage_chest.xml entities.
-- Currently the storage chest feature is NOT IMPLEMENTED.
-- This file exists for future use when storage chests are added.

local entity_id = GetUpdatedEntityID()

function interacting(entity_who_interacted, entity_interacted, interactable_name)
    -- Call the survival system to open the chest UI
    CrossCall("survival_open_chest", entity_id)
end

