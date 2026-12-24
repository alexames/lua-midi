-- Makes `require 'lua-midi...'` load this checkout's sources instead of an
-- installed package. Run it before a test, for example through LUA_INIT:
--
--   LUA_INIT=@support/use_sources.lua lua test_event.lua

local path = debug.getinfo(1, 'S').source:match('^@(.*)$')
local root = (path:match('^(.*[/\\])') or './') .. '../../'

local files = {['lua-midi'] = 'init'}

-- Lua 5.1 calls the list `loaders`; llx.compat may not be reachable yet.
local searchers = package['searchers'] or package['loaders']
table.insert(searchers, 2, function(name)
  local file = files[name] or name:match('^lua%-midi%.([%w_]+)$')
  if not file then return nil end
  local chunk, message = loadfile(root .. 'src/' .. file .. '.lua')
  return chunk or ('\n\t' .. message)
end)
