-- Each name is a themes/<name>.orc and .sco pair. Levels cycle through the
-- pool in order.
local themes = {
  directory = "lib/partitura/themes/",
  main = "bytebeat",
  names = {
    "reverb_mirage",
    "bytewave_reactor",
    "circuit_run",
    "bytebeat",
    "sky_grid",
    "shadow_sector",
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

function themes.paths(name)
  return themes.directory .. name .. ".orc", themes.directory .. name .. ".sco"
end

return themes
