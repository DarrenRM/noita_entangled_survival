-- Dropped Backpack Interaction Script
-- Called when player interacts with a dropped backpack via InteractableComponent
--
-- NOTE: This script exists for potential future use with InteractableComponent.
-- Currently, dropped backpack interaction is handled via proximity detection
-- in dropped_backpack.lua (check_proximity + E key in survival.lua).
-- This file is kept for reference and potential alternative interaction method.

local entity_id = GetUpdatedEntityID()

function interacting(entity_who_interacted, entity_interacted, interactable_name)
    -- Call the survival system to open the dropped backpack UI
    CrossCall("survival_open_dropped_backpack", entity_id)
end

