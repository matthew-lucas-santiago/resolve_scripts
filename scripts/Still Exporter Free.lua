-- Still Exporter Free: internal Lua only; no UIManager or external bridge.
-- Select a clip on the Fusion page before launching so AskUser has a composition.
-- Choose an existing folder. Progress and detailed errors go to Workspace > Console.

local function fail(message)
  error(message, 0)
end

local function clean(value, fallback)
  local text = tostring(value or ""):gsub('[%c<>:"/\\|?*]', "_")
  text = text:gsub("^%s+", ""):gsub("[%s%.]+$", "")
  if text == "" then text = fallback end
  -- Preserve complete UTF-8 characters when limiting filename length.
  if #text > 80 then
    local boundary = 81
    while boundary > 1 do
      local byte = text:byte(boundary)
      if not byte or byte < 128 or byte >= 192 then break end
      boundary = boundary - 1
    end
    text = text:sub(1, boundary - 1)
  end
  return text
end

local function timecode(timeline)
  local start = timeline:GetStartTimecode()
  if type(start) ~= "string" or start == "" then
    fail("Resolve did not return the timeline starting timecode.")
  end
  local rate = tonumber(timeline:GetSetting("timelineFrameRate"))
  if not rate or rate <= 0 then fail("Cannot read the timeline frame rate.") end
  local nominal = math.floor(rate + 0.5)
  local drop = 0
  if start:find(";", 1, true) then
    for _, spec in ipairs({{30, 2}, {60, 4}, {120, 8}}) do
      if math.abs(rate - spec[1] * 1000 / 1001) < 0.02 then
        nominal, drop = spec[1], spec[2]
        break
      end
    end
    if drop == 0 then fail("Unsupported drop-frame frame rate.") end
  end
  local function frames(text)
    if type(text) ~= "string" or text == "" then
      fail("Resolve did not return a timeline playhead timecode. No frame position will be guessed.")
    end
    local h, m, s, f = text:match("^(%d%d):(%d%d):(%d%d)[:;](%d%d%d?)$")
    h, m, s, f = tonumber(h), tonumber(m), tonumber(s), tonumber(f)
    if not h or h >= 24 or m >= 60 or s >= 60 or f >= nominal then
      fail("Invalid timecode: " .. tostring(text))
    end
    if drop > 0 and m % 10 ~= 0 and s == 0 and f < drop then
      fail("Invalid drop-frame timecode: " .. text)
    end
    local minutes = h * 60 + m
    return ((h * 3600 + m * 60 + s) * nominal + f)
      - drop * (minutes - math.floor(minutes / 10))
  end
  local function label(frame)
    frame = frame % (nominal * 86400 - drop * 1296)
    if drop > 0 then
      local ten = nominal * 600 - drop * 9
      local remainder = frame % ten
      local extra = drop * 9 * math.floor(frame / ten)
      if remainder >= drop then
        extra = extra + drop * math.floor((remainder - drop) / (nominal * 60 - drop))
      end
      frame = frame + extra
    end
    local seconds = math.floor(frame / nominal)
    return string.format("%02d:%02d:%02d%s%02d",
      math.floor(seconds / 3600), math.floor(seconds / 60) % 60,
      seconds % 60, drop > 0 and ";" or ":", frame % nominal)
  end
  local origin = frames(start)
  return {
    frames = frames,
    label = label,
    at = function(offset) return label(origin + offset) end,
  }
end

local function read_playhead(app, timeline, codec)
  local current = timeline:GetCurrentTimecode()
  if type(current) == "string" and current ~= "" then
    codec.frames(current)
    return current
  end
  -- Fusion can have a composition playhead but no timeline-viewer timecode.
  -- Read from Edit, then restore the page before showing the Fusion dialog.
  local original_page = app:GetCurrentPage()
  if type(original_page) ~= "string" or original_page == "" then
    fail("Cannot determine the current page to safely read the timeline playhead.")
  end
  print("Still Exporter Free: no timeline timecode on this page; reading it from Edit.")
  local ok, result = pcall(function()
    if not app:OpenPage("edit") then fail("Cannot open Edit to read the playhead.") end
    for _ = 1, 20 do
      local value = timeline:GetCurrentTimecode()
      if type(value) == "string" and value ~= "" then
        codec.frames(value)
        return value
      end
      bmd.wait(0.05)
    end
    fail("Resolve returned no timeline playhead timecode, including on the Edit page. Open the timeline on Edit and confirm the viewer displays a frame, then try again.")
  end)
  local restored, restore_result = pcall(function() return app:OpenPage(original_page) end)
  if not restored or not restore_result then
    fail("Could not restore the original page after reading the playhead. " .. (ok and "" or tostring(result)))
  end
  if not ok then fail(result) end
  return result
end

local function timeline_markers(timeline)
  local markers = {}
  for key, data in pairs(timeline:GetMarkers() or {}) do
    local offset = tonumber(key)
    if not offset or offset ~= math.floor(offset) then
      fail("A timeline marker is not on an integral frame.")
    end
    markers[#markers + 1] = {offset = offset, data = data or {}}
  end
  table.sort(markers, function(a, b) return a.offset < b.offset end)
  return markers
end

local function existing_files(storage, folder)
  local files = storage:GetFileList(folder)
  if type(files) ~= "table" then
    fail("Cannot list the destination. Choose an existing, readable folder.")
  end
  local used = {}
  for _, path in pairs(files) do
    local name = tostring(path):match("([^/\\]+)$")
    if name then used[name:lower()] = true end
  end
  return used
end

local function position(timeline, target, codec)
  if not timeline:SetCurrentTimecode(target) then
    fail("Cannot move the playhead to " .. target)
  end
  -- bmd.wait is the internal Lua wait helper. Fail rather than busy-spin.
  for _ = 1, 100 do
    local value = timeline:GetCurrentTimecode()
    if type(value) == "string" and value ~= "" and codec.frames(value) == codec.frames(target) then
      bmd.wait(0.3)
      value = timeline:GetCurrentTimecode()
      if type(value) == "string" and value ~= "" and codec.frames(value) == codec.frames(target) then
        return
      end
    end
    bmd.wait(0.05)
  end
  fail("The playhead did not settle at " .. target)
end

local startup_stage = "starting"
local dialog_composition

local function main()
  print("Still Exporter Free: starting Lua exporter.")
  startup_stage = "connecting to Resolve"
  local app = resolve
  -- The bundled Lua examples use Resolve(); not every launch provides resolve.
  if not app and type(Resolve) == "function" then app = Resolve() end
  if not app then fail("Launch this Lua script inside Resolve, not externally.") end
  startup_stage = "finding the current Fusion composition"
  local fusion_app = fu or fusion or app:Fusion()
  local composition = fusion_app and fusion_app:GetCurrentComp()
  if not composition then
    fail("Select a video clip and open the Fusion page, then launch again.")
  end
  dialog_composition = composition
  startup_stage = "checking available Lua helpers"
  if not bmd or type(bmd.wait) ~= "function" then
    fail("This Lua environment does not provide the required wait helper.")
  end
  startup_stage = "reading the active project and timeline"
  local manager = app:GetProjectManager()
  local project = manager and manager:GetCurrentProject()
  if not project then fail("No active project.") end
  local timeline = project:GetCurrentTimeline()
  if not timeline then fail("No active timeline.") end
  if type(project.ExportCurrentFrameAsStill) ~= "function" then
    fail("Current-frame export is unavailable in this Resolve build.")
  end
  local storage = app:GetMediaStorage()
  startup_stage = "reading timeline timecode and markers"
  local codec = timecode(timeline)
  local markers = timeline_markers(timeline)
  startup_stage = "reading the original timeline playhead"
  local original = read_playhead(app, timeline, codec)

  startup_stage = "opening the capture dialog"
  print("Still Exporter Free: opening capture dialog.")
  local selection = composition:AskUser("Still Exporter Free", {
    {"Mode", "Dropdown", Options = {"Current Playhead", "Timeline Markers"}, Default = 0},
    {"Destination", "PathBrowse", Name = "Existing export folder"},
    {"Info", "Text", ReadOnly = true, Lines = 4, Wrap = true,
      Default = string.format("%d timeline markers detected.\nChoose the Stills folder created on your Desktop by the installer, or another existing folder.\nPNG only. Progress appears in Workspace > Console.", #markers)},
  })
  if not selection then return end
  local folder = tostring(selection.Destination or ""):gsub("[/\\]+$", "")
  if folder == "" then fail("Choose an existing export folder.") end
  if fusion_app.MapPath then folder = fusion_app:MapPath(folder) end

  local tasks = {}
  if tonumber(selection.Mode) == 1 then
    if #markers == 0 then fail("No timeline markers found.") end
    local length = timeline:GetEndFrame() - timeline:GetStartFrame()
    for index, marker in ipairs(markers) do
      tasks[#tasks + 1] = {
        tc = codec.at(marker.offset), data = marker.data,
        index = index, in_range = marker.offset >= 0 and marker.offset < length,
      }
    end
  else
    tasks[1] = {tc = original, index = 1, in_range = true}
  end
  existing_files(storage, folder)
  local confirmation = composition:AskUser("Confirm PNG Export", {
    {"Summary", "Text", ReadOnly = true, Lines = 6, Wrap = true,
      Default = string.format("Export %d still(s) to:\n%s\n\nClick OK to begin. Do not edit or switch timelines during export.", #tasks, folder)},
  })
  if not confirmation then return end

  local success, errors = 0, {}
  local page = app:GetCurrentPage()
  local ok, fatal = pcall(function()
    if not app:OpenPage("edit") then fail("Cannot open the Edit page for capture.") end
    for _, task in ipairs(tasks) do
      local captured, message = pcall(function()
        local active = manager:GetCurrentProject()
        local current = active and active:GetCurrentTimeline()
        if not active or not current
          or active:GetUniqueId() ~= project:GetUniqueId()
          or current:GetUniqueId() ~= timeline:GetUniqueId() then
          fail("Active project or timeline changed.")
        end
        if not task.in_range then fail("Marker is outside the timeline.") end
        position(timeline, task.tc, codec)
        local subject = "Still"
        if task.data then
          local name = tostring(task.data.name or "")
          local generic = name:lower():gsub("[%s_%-%d]", "")
          if generic == "" or generic == "marker" or generic == "unnamed" or generic == "untitled" then
            subject = string.format("Marker_%03d", task.index)
          else
            subject = clean(name, string.format("Marker_%03d", task.index))
          end
        end
        local stem = clean(timeline:GetName(), "Timeline") .. "_" .. subject .. "_" .. task.tc:gsub("[:;]", "-")
        local used = existing_files(storage, folder)
        local filename = stem .. ".png"
        local suffix = 2
        while used[filename:lower()] do
          filename = string.format("%s_%03d.png", stem, suffix)
          suffix = suffix + 1
        end
        if not project:ExportCurrentFrameAsStill(folder .. "/" .. filename) then
          fail("PNG export failed. Check write permissions and frame availability.")
        end
        local after = existing_files(storage, folder)
        if not after[filename:lower()] then fail("Resolve reported success but the PNG was not found.") end
        if codec.frames(timeline:GetCurrentTimecode()) ~= codec.frames(task.tc) then
          fail("Playhead changed during capture; inspect the exported PNG.")
        end
      end)
      if captured then
        success = success + 1
      else
        errors[#errors + 1] = task.tc .. ": " .. tostring(message)
      end
      print(string.format("Still Exporter Free: %d/%d processed; %d exported; %d failed.", task.index, #tasks, success, #errors))
    end
  end)
  local restored, restore_error = pcall(position, timeline, original, codec)
  if page then pcall(function() app:OpenPage(page) end) end
  local summary = string.format("Successfully exported: %d still(s)\nFailed: %d still(s)\nDestination:\n%s", success, #errors, folder)
  if not ok then summary = summary .. "\nStopped: " .. tostring(fatal) end
  if not restored then summary = summary .. "\nPlayhead restoration failed: " .. tostring(restore_error) end
  for _, message in ipairs(errors) do print(message) end
  print(summary)
  composition:AskUser("Export Complete", {
    {"Summary", "Text", ReadOnly = true, Lines = 8, Wrap = true, Default = summary},
  })
end

local ok, message = pcall(main)
if not ok then
  local detail = "Stopped while " .. startup_stage .. ":\n" .. tostring(message)
  print("Still Exporter Free: " .. detail)
  if dialog_composition then
    local shown, dialog_error = pcall(function()
      dialog_composition:AskUser("Still Exporter Free — Error", {
        {"Error", "Text", ReadOnly = true, Lines = 7, Wrap = true, Default = detail},
      })
    end)
    if not shown then print("Error dialog unavailable: " .. tostring(dialog_error)) end
  end
end
