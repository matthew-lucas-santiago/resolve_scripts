-- Run with Resolve's bundled fuscript; mocks do not connect to Resolve.
local source = assert(arg and arg[1], "Pass the path to Still Exporter Free.lua")
local function check(condition, message)
  if not condition then error(message or "Assertion failed", 0) end
end

local function scenario(options)
  local current = options.original or options.start or "01:00:00:00"
  local original = current
  local page = "fusion"
  local files, exports, attempts, seeks = {}, {}, 0, {}
  for _, name in ipairs(options.existing or {}) do files[name] = true end
  local timeline = {}
  function timeline:GetStartTimecode() return options.start or "01:00:00:00" end
  function timeline:GetSetting() return options.rate or "24" end
  function timeline:GetMarkers() return options.markers or {} end
  function timeline:GetCurrentTimecode()
    if options.nil_always or (options.nil_on_fusion and page == "fusion") then return nil end
    return current
  end
  function timeline:SetCurrentTimecode(tc)
    seeks[#seeks + 1] = tc
    current = tc
    return true
  end
  function timeline:GetName() return "Café Timeline" end
  function timeline:GetStartFrame() return 86400 end
  function timeline:GetEndFrame() return 200000 end
  function timeline:GetUniqueId() return "timeline" end
  local project = {}
  function project:GetCurrentTimeline() return timeline end
  function project:GetUniqueId() return "project" end
  function project:ExportCurrentFrameAsStill(path)
    attempts = attempts + 1
    if options.fail_at == attempts then return false end
    local name = path:match("([^/]+)$")
    check(not files[name], "An existing PNG would be overwritten")
    files[name] = true
    exports[#exports + 1] = {name = name, tc = current}
    return true
  end
  local manager = {}
  function manager:GetCurrentProject() return project end
  local storage = {}
  function storage:GetFileList(folder)
    local result = {}
    for name in pairs(files) do result[#result + 1] = folder .. "/" .. name end
    return result
  end
  local dialogs = 0
  local summary = ""
  local composition = {}
  function composition:AskUser(title, fields)
    dialogs = dialogs + 1
    if dialogs == 1 then
      if options.cancel then return nil end
      return {Mode = options.mode or 0, Destination = "/existing Stills/"}
    elseif dialogs == 2 then
      if options.cancel_confirm then return nil end
      return {}
    else
      summary = fields[1].Default
      return {}
    end
  end
  local fusion = {}
  function fusion:GetCurrentComp() return composition end
  function fusion:MapPath(path) return path end
  local resolve = {}
  function resolve:GetProjectManager() return manager end
  function resolve:GetMediaStorage() return storage end
  function resolve:GetCurrentPage() return page end
  function resolve:OpenPage(value) page = value; return true end
  local messages = {}
  local environment = setmetatable({
    resolve = options.factory_only and false or resolve, fu = fusion,
    Resolve = function() return resolve end,
    bmd = {wait = function() end},
    print = function(message) messages[#messages + 1] = message end,
  }, {__index = _G})
  if options.factory_only then environment.resolve = false end
  local chunk = assert(loadfile(source))
  setfenv(chunk, environment)
  chunk()
  check(current == original, "Original playhead was not restored")
  check(page == "fusion", "Original page was not restored")
  return exports, summary, messages, seeks
end

local exports = scenario({})
check(#exports == 1 and exports[1].tc == "01:00:00:00", "Current playhead export failed")
check(exports[1].name == "Café Timeline_Still_01-00-00-00.png", "Unicode name changed")
exports = scenario({factory_only = true})
check(#exports == 1, "Resolve() initialization failed without a resolve global")
exports = scenario({nil_on_fusion = true})
check(#exports == 1 and exports[1].tc == "01:00:00:00", "Edit-page timecode fallback failed")

exports = scenario({existing = {"Café Timeline_Still_01-00-00-00.png"}})
check(exports[1].name == "Café Timeline_Still_01-00-00-00_002.png", "Collision suffix failed")

local summary
exports, summary = scenario({mode = 1, fail_at = 2, markers = {
  [48] = {name = "End", duration = 1},
  [0] = {name = "Marker 1", duration = 100},
  [24] = {name = "Product", duration = 1},
}})
check(#exports == 2, "Batch did not continue after failure")
check(exports[1].name:find("Marker_001", 1, true), "Generic name not numbered")
check(exports[2].tc == "01:00:02:00", "Markers not sorted or duration changed capture")
check(summary:find("Failed: 1", 1, true), "Failure summary incorrect")

for _, spec in ipairs({
  {rate = "29.97", start = "01:00:00;00", offset = 1800, expected = "01:01:00;02"},
  {rate = "29.97", start = "00:00:00;00", offset = 17982, expected = "00:10:00;00"},
  {rate = "29.97", start = "00:00:00;00", offset = 107892, expected = "01:00:00;00"},
  {rate = "59.94", start = "01:00:00;00", offset = 3600, expected = "01:01:00;04"},
  {rate = "119.88", start = "01:00:00;00", offset = 7200, expected = "01:01:00;08"},
  {rate = "23.976", start = "01:00:00:00", offset = 240, expected = "01:00:10:00"},
  {rate = "25", start = "10:00:00:00", offset = 25, expected = "10:00:01:00"},
  {rate = "24", start = "23:59:59:23", offset = 1, expected = "00:00:00:00"},
}) do
  exports = scenario({mode = 1, rate = spec.rate, start = spec.start,
    markers = {[spec.offset] = {name = "Frame"}}})
  check(#exports == 1 and exports[1].tc == spec.expected,
    "Timecode boundary failed: " .. spec.expected)
end

exports = scenario({cancel = true})
check(#exports == 0, "Initial Cancel exported a frame")
exports = scenario({cancel_confirm = true})
check(#exports == 0, "Confirmation Cancel exported a frame")
local messages
exports, summary, messages = scenario({nil_always = true})
check(#exports == 0, "Export proceeded without an original playhead")
check(table.concat(messages, "\n"):find("including on the Edit page", 1, true), "Missing timecode not explained")
exports, summary, messages = scenario({mode = 1})
check(#exports == 0 and table.concat(messages, "\n"):find("No timeline markers", 1, true), "Missing markers not reported")
exports = scenario({mode = 1, markers = {[-1] = {name = "Invalid"}}})
check(#exports == 0, "Out-of-range marker exported")
print("PASS: current frame, sorted markers, naming, collisions, failure continuation, restoration, cancellation, and timecode boundaries")
