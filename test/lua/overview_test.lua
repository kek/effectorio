-- Pure Lua 5.4 mocks for the production and map overview; no Factorio server.
package.path = 'mods/effectorio/?.lua;' .. package.path
defines = {flow_precision_index = {one_minute = 1, ten_minutes = 2, one_hour = 3}}
local function check(ok, code, message) if not ok then error({code = code, message = message}, 0) end end
local function integer(v, label, lo, hi)
  check(type(v) == 'number' and v >= lo and v <= hi and v == math.floor(v), 'invalid_argument', label)
  return v
end
local function fails(code, fn)
  local ok, err = pcall(fn)
  assert(not ok and type(err) == 'table' and err.code == code, 'expected ' .. code .. ', got ' .. tostring(err))
end

local flows = {
  ['iron-plate'] = {input = {120, 1100}, output = {90, 1000}},
  ['iron-gear-wheel'] = {input = {30, 250}, output = {0, 0}},
  ['wood'] = {input = {0, 0}, output = {0, 0}},
}
local stats = {input_counts = {}, output_counts = {}}
for name in pairs(flows) do stats.input_counts[name] = 1; stats.output_counts[name] = 1 end
stats.get_flow_count = function(f)
  assert(f.count == true)
  return flows[f.name][f.category][f.precision_index] + 0.2
end

local function box(x, y, w, h)
  return {left_top = {x = x, y = y}, right_bottom = {x = x + (w or 1), y = y + (h or 1)}}
end
local entities = {
  own = {
    {type = 'assembling-machine', bounding_box = box(2, 2, 3, 3)},
    {type = 'transport-belt', bounding_box = box(-6, 0)},
    {type = 'character', bounding_box = box(-6, -6)},
    {type = 'electric-pole', bounding_box = box(6, -6)},
  },
  enemy = {{type = 'unit-spawner', bounding_box = box(-8, 6, 2, 2)}},
  resource = {{type = 'resource', bounding_box = box(2, 2)}, {type = 'resource', bounding_box = box(6, 6)}},
}
local force = {name = 'player', get_item_production_statistics = function(s) assert(s.name == 'nauvis'); return stats end}
local surface = {name = 'nauvis',
  find_entities_filtered = function(f)
    assert(f.area[1][1] == -8 and f.area[2][1] == 8 and f.limit == 20001)
    if f.force == force then return entities.own end
    if f.force == 'enemy' then return entities.enemy end
    assert(f.type == 'resource'); return entities.resource
  end,
  is_chunk_generated = function() return true end,
  get_tile = function(x, y)
    return {valid = true, collides_with = function() return x < -4 and y < -4 end}
  end}
local observer = {valid = true, position = {x = 0.4, y = 0.6}, force = force, surface = surface}

local methods = {}
require('overview').register(methods, {check = check, integer = integer,
  position = function(p) return {x = p.x, y = p.y} end,
  distance = function(a, b) return math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2) end,
  status_names = {[1] = 'working', [2] = 'no_power'},
  observer = function() return observer end})

local p = methods.inspect_production{window = '1m'}
assert(p.window == '1m' and p.ticks == 3600 and not p.truncated)
assert(#p.items == 2, 'items with no flow are omitted')
assert(p.items[1].name == 'iron-plate' and p.items[1].produced == 120 and p.items[1].consumed == 90)
assert(p.items[2].name == 'iron-gear-wheel' and p.items[2].produced == 30)
assert(methods.inspect_production{window = '10m'}.items[1].produced == 1100)
fails('invalid_argument', function() methods.inspect_production{window = '5m'} end)

local m = methods.inspect_map{radius = 8}
assert(m.x == -8 and m.y == -8 and m.cell == 1 and #m.rows == 16 and #m.rows[1] == 16)
local function at(x, y) local r = m.rows[y - m.y + 1]; return r:sub(x - m.x + 1, x - m.x + 1) end
assert(at(0, 0) == '@', 'live character is marked')
assert(at(2, 2) == 'm' and at(4, 4) == 'm', 'machines fill their bounding box over ore')
assert(at(-6, 0) == 'b' and at(6, -6) == 'o' and at(6, 6) == 'r')
assert(at(-8, 6) == 'e' and at(-7, 7) == 'e')
assert(at(-6, -6) == 'w', 'the character entity is skipped and water shows')
assert(at(0, -6) == '.')
fails('invalid_argument', function() methods.inspect_map{radius = 200} end)

-- Without a character the map still renders from the observer, without '@'.
observer = {position = {x = 0, y = 0}, force = force, surface = surface}
assert(methods.inspect_map{radius = 8}.rows[9]:sub(9, 9) == '.')
-- A large radius keeps the grid at most 64 cells wide.
surface.find_entities_filtered = function() return {} end
local big = methods.inspect_map{radius = 128}
assert(big.cell == 4 and #big.rows == 64 and #big.rows[1] == 64)
-- Fluid entities in a square: only own entities with fluid boxes are listed.
observer = {valid = true, position = {x = 0, y = 0}, force = force, surface = surface}
local tank = {name = 'storage-tank', position = {x = 1.5, y = 1.5}, status = 1,
  prototype = {fluidbox_prototypes = {{}}}, fluids_count = 1,
  get_fluid = function(i) assert(i == 1); return {name = 'water', amount = 1000, temperature = 15} end}
local pipe = {name = 'pipe', position = {x = 3.5, y = 1.5}, status = 2,
  prototype = {fluidbox_prototypes = {{}}}, fluids_count = 1, get_fluid = function() return nil end}
local chest = {name = 'iron-chest', position = {x = 0.5, y = 0.5}, prototype = {}}
surface.find_entities_filtered = function(f)
  assert(f.force == force and f.area[1][1] == -4 and f.area[2][2] == 4)
  return {tank, chest, pipe}
end
local fl = methods.inspect_fluids{position = {x = 0, y = 0}, radius = 4}
assert(#fl.entities == 2 and not fl.truncated)
assert(fl.entities[1].name == 'storage-tank' and fl.entities[1].fluids[1].amount == 1000 and fl.entities[1].status == 'working')
assert(fl.entities[2].name == 'pipe' and #fl.entities[2].fluids == 0 and fl.entities[2].status == 'no_power')
fails('invalid_argument', function() methods.inspect_fluids{position = {x = 0, y = 0}, radius = 9} end)
fails('out_of_range', function() methods.inspect_fluids{position = {x = 70, y = 0}, radius = 4} end)
print('overview tests passed')
