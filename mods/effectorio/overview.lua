-- Read-only factory overview: item production rates and a coarse schematic map.
-- Both observe from the observer, so they also work without a live character.
local M = {}

local windows = {['1m'] = 'one_minute', ['10m'] = 'ten_minutes', ['1h'] = 'one_hour'}
local window_ticks = {['1m'] = 3600, ['10m'] = 36000, ['1h'] = 216000}

-- Map cells show their highest-priority content. Lower rank wins.
local order = 'e@mdpticbfor'
local rank = {}
for i = 1, #order do rank[order:sub(i, i)] = i end
local EMPTY = #order + 1
local kinds = {
  ['assembling-machine'] = 'm', furnace = 'm', lab = 'm', ['rocket-silo'] = 'm',
  ['mining-drill'] = 'd',
  boiler = 'p', generator = 'p', ['offshore-pump'] = 'p', ['solar-panel'] = 'p',
  accumulator = 'p', reactor = 'p', ['burner-generator'] = 'p',
  ['ammo-turret'] = 't', ['electric-turret'] = 't', ['fluid-turret'] = 't',
  wall = 't', gate = 't', radar = 't',
  inserter = 'i',
  container = 'c', ['logistic-container'] = 'c',
  ['transport-belt'] = 'b', ['underground-belt'] = 'b', splitter = 'b', loader = 'b',
  ['loader-1x1'] = 'b',
  pipe = 'f', ['pipe-to-ground'] = 'f', ['storage-tank'] = 'f', pump = 'f',
}
local skipped = {character = true, ['entity-ghost'] = true, ['tile-ghost'] = true,
  ['item-request-proxy'] = true, ['character-corpse'] = true, corpse = true,
  ['item-entity'] = true}
local LIMIT = 20000

function M.register(methods, ctx)
  local check, integer = ctx.check, ctx.integer

  methods.inspect_production = function(a)
    check(type(a) == 'table', 'invalid_argument', 'arguments are required')
    local window = a.window
    check(windows[window] ~= nil, 'invalid_argument', 'window must be 1m, 10m or 1h')
    local o = ctx.observer()
    local index = defines.flow_precision_index[windows[window]]
    local stats = o.force.get_item_production_statistics(o.surface)
    local names = {}
    for n in pairs(stats.input_counts) do names[n] = true end
    for n in pairs(stats.output_counts) do names[n] = true end
    local items = {}
    for n in pairs(names) do
      local function flow(category)
        return math.floor(stats.get_flow_count{name = n, category = category,
          precision_index = index, count = true} + 0.5)
      end
      local produced, consumed = flow('input'), flow('output')
      if produced > 0 or consumed > 0 then
        items[#items + 1] = {name = n, produced = produced, consumed = consumed}
      end
    end
    table.sort(items, function(x, y)
      local ax, ay = math.max(x.produced, x.consumed), math.max(y.produced, y.consumed)
      if ax ~= ay then return ax > ay end
      return x.name < y.name
    end)
    local out = {window = window, ticks = window_ticks[window], items = {}, truncated = #items > 64}
    for i = 1, math.min(#items, 64) do out.items[i] = items[i] end
    return out
  end

  -- Every own fluid-holding entity in a small square, to trace pipes and tanks.
  methods.inspect_fluids = function(a)
    check(type(a) == 'table', 'invalid_argument', 'arguments are required')
    local p = ctx.position(a.position)
    local radius = integer(a.radius, 'radius', 1, 8)
    local o = ctx.observer()
    check(ctx.distance(o.position, p) <= 64, 'out_of_range', 'position is more than 64 tiles away')
    local found = o.surface.find_entities_filtered{force = o.force,
      area = {{p.x - radius, p.y - radius}, {p.x + radius, p.y + radius}}}
    local out = {entities = {}, truncated = false}
    for _, e in ipairs(found) do
      if next(e.prototype.fluidbox_prototypes or {}) then
        if #out.entities == 64 then out.truncated = true; break end
        local fluids = {}
        for i = 1, math.min(e.fluids_count or 0, 16) do
          local f = e.get_fluid(i)
          if f then fluids[#fluids + 1] = {name = f.name, amount = f.amount, temperature = f.temperature or 0} end
        end
        out.entities[#out.entities + 1] = {name = e.name, position = {x = e.position.x, y = e.position.y},
          status = ctx.status_names[e.status] or '', fluids = fluids}
      end
    end
    return out
  end

  methods.inspect_map = function(a)
    check(type(a) == 'table', 'invalid_argument', 'arguments are required')
    local radius = integer(a.radius, 'radius', 8, 128)
    local o = ctx.observer()
    local cell = math.ceil(2 * radius / 64)
    local n = math.ceil(2 * radius / cell)
    local left = math.floor(o.position.x) - radius
    local top = math.floor(o.position.y) - radius
    local area = {{left, top}, {left + n * cell, top + n * cell}}
    local grid, truncated = {}, false
    for i = 1, n * n do grid[i] = EMPTY end
    local function index(v, origin)
      local i = math.floor((v - origin) / cell)
      if i < 0 or i >= n then return nil end
      return i
    end
    local function mark_cell(cx, cy, symbol)
      local i = cy * n + cx + 1
      if rank[symbol] < grid[i] then grid[i] = rank[symbol] end
    end
    local function mark(e, symbol)
      local box = e.bounding_box
      local x1, y1 = index(math.max(box.left_top.x, left), left), index(math.max(box.left_top.y, top), top)
      local x2 = index(math.min(box.right_bottom.x - 0.01, left + n * cell - 0.01), left)
      local y2 = index(math.min(box.right_bottom.y - 0.01, top + n * cell - 0.01), top)
      if not (x1 and y1 and x2 and y2) then return end
      for cy = y1, y2 do
        for cx = x1, x2 do mark_cell(cx, cy, symbol) end
      end
    end
    local function find(filter)
      filter.area, filter.limit = area, LIMIT + 1
      local found = o.surface.find_entities_filtered(filter)
      if #found > LIMIT then truncated = true end
      return found, math.min(#found, LIMIT)
    end
    local own, count = find{force = o.force}
    for i = 1, count do
      local e = own[i]
      if not skipped[e.type] then mark(e, kinds[e.type] or 'o') end
    end
    local enemies
    enemies, count = find{force = 'enemy'}
    for i = 1, count do mark(enemies[i], 'e') end
    local ores
    ores, count = find{type = 'resource'}
    for i = 1, count do mark(ores[i], 'r') end
    for cy = 0, n - 1 do
      for cx = 0, n - 1 do
        local x, y = left + (cx + 0.5) * cell, top + (cy + 0.5) * cell
        if grid[cy * n + cx + 1] == EMPTY and o.surface.is_chunk_generated{
            x = math.floor(x / 32), y = math.floor(y / 32)} then
          local tile = o.surface.get_tile(x, y)
          if tile.valid and tile.collides_with('water_tile') then grid[cy * n + cx + 1] = 0 end
        end
      end
    end
    if o.valid then
      local cx, cy = index(o.position.x, left), index(o.position.y, top)
      if cx and cy then mark_cell(cx, cy, '@') end
    end
    local rows = {}
    for cy = 0, n - 1 do
      local row = {}
      for cx = 0, n - 1 do
        local r = grid[cy * n + cx + 1]
        row[cx + 1] = r == 0 and 'w' or r == EMPTY and '.' or order:sub(r, r)
      end
      rows[cy + 1] = table.concat(row)
    end
    return {x = left, y = top, cell = cell, rows = rows, truncated = truncated}
  end
end

return M
