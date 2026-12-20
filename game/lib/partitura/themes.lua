-- Each name is a themes/<name>.orc and .sco pair. Levels walk the pool in
-- order, so append new pieces: inserting one changes the piece of every later
-- level.
local themes = {
  directory = "lib/partitura/themes/",
  main = "bytebeat",
  -- A level's piece leads with the long turn, then every other piece takes a
  -- short one, so a long level does not loop a single piece.
  lead_seconds = 120,
  guest_seconds = 60,
  names = {
    "reverb_mirage",
    "bytewave_reactor",
    "circuit_run",
    "bytebeat",
    "sky_grid",
    "shadow_sector",
    "ratio_cascade",
  },
}

-- level_id is a zero padded string ("01"); endless mode has none and gets main.
function themes.for_level(level_id)
  local level_number = tonumber(level_id) or 0
  if level_number < 1 then
    return themes.main
  end
  return themes.names[(level_number - 1) % #themes.names + 1]
end

-- Returns the lead, then the rest of the pool in order from the piece after
-- it, wrapping. A lead from outside the pool is followed by the whole pool.
function themes.rotation(lead)
  local count = #themes.names
  local lead_index = 0
  for index, name in ipairs(themes.names) do
    if name == lead then
      lead_index = index
    end
  end

  local rotation = { lead }
  for offset = 1, count do
    local name = themes.names[(lead_index + offset - 1) % count + 1]
    if name ~= lead then
      rotation[#rotation + 1] = name
    end
  end
  return rotation
end

function themes.paths(name)
  return themes.directory .. name .. ".orc", themes.directory .. name .. ".sco"
end

return themes
