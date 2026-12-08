-- Logistic and construction robot capabilities: requests, network observation,
-- ghost placement and deconstruction orders. API target: Factorio 2.1.
local M = {}

local MAX_REQUESTS = 20
local MAX_ITEMS = 32
local directions = {north = true, east = true, south = true, west = true}

function M.register(methods, ctx)
  local check, integer, position = ctx.check, ctx.integer, ctx.position

  local function args(a)
    check(type(a) == 'table', 'invalid_argument', 'arguments are required')
    return a
  end
  local function nearby(o, p)
    check(ctx.distance(o.position, p) <= 64, 'out_of_range', 'position is more than 64 tiles away')
  end
  local function generated(surface, p)
    check(surface.is_chunk_generated{x = math.floor(p.x / 32), y = math.floor(p.y / 32)},
      'not_generated', 'position is in an ungenerated chunk')
  end
  -- One entity of this name at the point, never a guess between several.
  local function entity_at(o, name, p)
    check(type(name) == 'string' and prototypes.entity[name], 'invalid_argument', 'unknown entity name')
    nearby(o, p)
    local found = o.surface.find_entities_filtered{name = name, position = p, limit = 2}
    check(#found > 0, 'not_found', 'no matching entity at position')
    check(#found == 1, 'ambiguous_target', 'several matching entities at position')
    return found[1]
  end

  local function read_requests(section)
    local out = {}
    if not section then return out end
    for i = 1, section.filters_count do
      local f = section.get_slot(i)
      if f and f.value and f.value.name then
        out[#out + 1] = {item = f.value.name, count = f.min or 0}
      end
    end
    return out
  end
  local function first_section(point)
    return point.sections_count > 0 and point.get_section(1) or point.add_section()
  end
  -- Replace the first manual section's requests with exactly these items.
  local function write_requests(point, requests)
    check(type(requests) == 'table' and #requests <= MAX_REQUESTS, 'invalid_argument',
      'requests must be a list of at most ' .. MAX_REQUESTS)
    local seen = {}
    for _, r in ipairs(requests) do
      check(type(r) == 'table' and type(r.item) == 'string' and prototypes.item[r.item],
        'invalid_argument', 'each request needs a known item')
      check(not seen[r.item], 'invalid_argument', 'duplicate request for ' .. r.item)
      seen[r.item] = true
      integer(r.count, 'count', 0, 100000)
    end
    local section = first_section(point)
    check(section and section.is_manual, 'unsupported_target', 'requests cannot be edited here')
    for i = section.filters_count, 1, -1 do section.clear_slot(i) end
    for i, r in ipairs(requests) do
      section.set_slot(i, {value = {type = 'item', name = r.item, quality = 'normal'}, min = r.count})
    end
    local applied = read_requests(section)
    check(#applied == #requests, 'request_failed', 'not every request was applied')
    return applied
  end

  -- The bot's own requests; robots deliver them into its inventory.
  methods.set_bot_requests = function(a)
    args(a)
    local c = ctx.character()
    check(c.force.character_logistic_requests, 'not_researched',
      'character logistic requests need the logistic robotics technology')
    local point = c.get_requester_point()
    check(point, 'unsupported_target', 'the character has no requester point')
    return {requests = write_requests(point, a.requests)}
  end

  -- Requests of a requester or buffer chest.
  methods.set_chest_requests = function(a)
    args(a)
    local c = ctx.character()
    local e = entity_at(c, a.name, position(a.position))
    check(e.force == c.force, 'invalid_target', 'expected a friendly entity')
    check(e.type == 'logistic-container', 'invalid_target', 'expected a logistic chest')
    local point = e.get_requester_point()
    check(point, 'invalid_target', 'only requester and buffer chests take requests')
    return {requests = write_requests(point, a.requests)}
  end

  -- The robot network covering a position, plus the bot's own requests.
  methods.inspect_logistics = function(a)
    args(a)
    local o = ctx.observer()
    local p = position(a.position)
    nearby(o, p)
    local out = {covered = false, roboports = 0, construction_robots = 0,
      construction_available = 0, logistic_robots = 0, logistic_available = 0,
      items = {}, truncated = false, requests = {}}
    if o.valid then
      local point = o.get_requester_point()
      if point and point.sections_count > 0 then out.requests = read_requests(point.get_section(1)) end
    end
    local network = o.surface.find_logistic_network_by_position(p, o.force)
    if not network then return out end
    out.covered = true
    out.roboports = #network.cells
    out.construction_robots = network.all_construction_robots
    out.construction_available = network.available_construction_robots
    out.logistic_robots = network.all_logistic_robots
    out.logistic_available = network.available_logistic_robots
    local contents = network.get_contents()
    table.sort(contents, function(x, y)
      if x.count ~= y.count then return x.count > y.count end
      return x.name < y.name
    end)
    out.truncated = #contents > MAX_ITEMS
    for i = 1, math.min(#contents, MAX_ITEMS) do
      out.items[i] = {name = contents[i].name, quality = contents[i].quality, count = contents[i].count}
    end
    return out
  end

  -- A ghost for construction robots to build, as a player places one.
  methods.place_ghost = function(a)
    args(a)
    local c = ctx.character()
    local p = position(a.position)
    nearby(c, p)
    generated(c.surface, p)
    local proto = type(a.name) == 'string' and prototypes.entity[a.name]
    check(proto and proto.items_to_place_this and #proto.items_to_place_this > 0,
      'invalid_argument', 'expected an entity that an item can place')
    check(directions[a.direction], 'invalid_argument', 'direction must be north, east, south or west')
    local spec = {name = a.name, position = p, direction = defines.direction[a.direction],
      force = c.force, build_check_type = defines.build_check_type.manual_ghost}
    check(c.surface.can_place_entity(spec), 'blocked', 'a ghost cannot be placed there')
    local ghost = c.surface.create_entity{name = 'entity-ghost', inner_name = a.name, position = p,
      direction = defines.direction[a.direction], force = c.force}
    check(ghost and ghost.valid, 'placement_failed', 'the ghost was not created')
    return {name = ghost.ghost_name, position = {x = ghost.position.x, y = ghost.position.y}}
  end

  -- Mark (or unmark) an own entity, tree or rock for construction robots to remove.
  methods.order_deconstruction = function(a)
    args(a)
    local c = ctx.character()
    local e = entity_at(c, a.name, position(a.position))
    check(e.force == c.force or e.type == 'tree' or e.type == 'simple-entity',
      'invalid_target', 'only own entities, trees and rocks can be marked')
    if a.cancel == true then
      e.cancel_deconstruction(c.force)
    else
      check(e.order_deconstruction(c.force), 'order_failed', 'the entity could not be marked')
    end
    return {name = e.name, position = {x = e.position.x, y = e.position.y},
      marked = e.to_be_deconstructed()}
  end
end

return M
