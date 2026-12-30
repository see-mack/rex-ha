-- An action that opens the block beside the focused pane. In init.lua,
-- require("rex-ha.action")("ha") adds `rex do ha`, also to the command palette,
-- and the user picks the name. It can't be in the plugin, because Rex ignores
-- actions that a plugin makes.

local FLAVOR = "dev.thisischris.rex.ha.dashboard"

return function(name)
  rex.action{
    name        = name,
    title       = "Open Home Assistant",
    description = "Opens the rex-ha dashboard beside this pane.",
    keywords    = "rex-ha dashboard lights home",
    run         = function(ctx)
      if not ctx.session_id then error("Run this in a pane inside Rex.", 0) end
      local _, problem = rex.session.new_split{
        session_id = ctx.session_id, anchor_id = ctx.block_id, direction = "horizontal", side = "after", focus = true,
        layout = rex.layout.block{ flavor = FLAVOR },
      }
      if problem then error(problem, 0) end
      -- Returns nothing, because `rex do` prints what an action returns.
    end,
  }
end
