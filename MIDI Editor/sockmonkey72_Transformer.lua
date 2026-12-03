-- @description MIDI Transformer
-- @version 1.1.0-beta.12
-- @author sockmonkey72
-- @about
--   # MIDI Transformer
-- @changelog
--   - add the ability to respect REAPER's "Options: CC selection follows note selection",
--     or ignore it (force CC movement with notes on/off), also in the quantizer script.
--   - fix multi-item selection scope bug
--   - fix inaccurate event counts with multi-item selections
-- @provides
--   {Transformer}/*
--   Transformer/icons/*
--   Transformer/tests/*
--   Transformer/tests/helpers/*
--   Transformer/types/*
--   {Transformer}/{lib}/{SMFParser}/*
--   Transformer/MIDIUtils.lua https://raw.githubusercontent.com/jeremybernstein/ReaScripts/refs/heads/jb/extents_fixup/MIDI/MIDIUtils.lua
--   Transformer Presets/Factory Presets/**/*.tfmrPreset > ../$path
--   [main=main,midi_editor,midi_eventlisteditor,midi_inlineeditor] sockmonkey72_Transformer.lua
--   [main=main,midi_editor,midi_eventlisteditor,midi_inlineeditor] sockmonkey72_TransformerQuantize.lua

-----------------------------------------------------------------------------

-- copyright (c) 2026 Jeremy Bernstein
-- note that the @provides path with $path only works due to a reapack-index hack (at the moment)

-----------------------------------------------------------------------------
--------------------------------- STARTUP -----------------------------------

local versionStr = '1.1.0-beta.12'

local r = reaper

-- local fontStyle = 'monospace'
local fontStyle = 'sans-serif'

-- resolve library path relative to script location
local scriptPath = debug.getinfo(1, 'S').source:match [[^@?(.*[\/])[^\/]-$]]
local function fileExists(path)
  local f = io.open(path, 'r')
  if f then f:close() return true end
  return false
end
local inTransformerFolder = false
if fileExists(scriptPath .. 'TransformerLib.lua') then
  inTransformerFolder = true
  package.path = scriptPath .. '?.lua;' .. package.path
elseif fileExists(scriptPath .. 'Transformer/TransformerLib.lua') then
  package.path = scriptPath .. 'Transformer/?.lua;' .. package.path
end

local tx = require 'TransformerLib'
local mu = tx.mu
local tg = require 'TransformerGlobal'
local gdefs = require 'TransformerGeneralDefs'
local quantizeUI = require 'TransformerQuantizeUI'
local mgdefs = require 'types/TransformerMetricGrid'
local evndefs = require 'types/TransformerEveryN'
local nmedefs = require 'types/TransformerNewMIDIEvent'
local evseldefs = require 'types/TransformerEventSelector'
-- NOTE: do NOT use Shared here, it will work, but that's not what it's for

local canStart = true

-- local function fileExists(name)
--   local f = io.open(name,'r')
--   if f ~= nil then io.close(f) return true else return false end
-- end

if not tx then
  r.ShowConsoleMsg('MIDI Transformer requires TransformerLib, which appears to not be present (should have been installed by ReaPack when installing this script. Please reinstall.\n')
  canStart = false
end

if canStart and not tx.startup() then
  r.ShowConsoleMsg('MIDI Transformer requires MIDIUtils, which appears to not be present (should have been installed by ReaPack when installing this script. Please reinstall.\n')
  canStart = false
end

if canStart and not r.APIExists('ImGui_GetBuiltinPath') then
  r.ShowConsoleMsg('MIDI Transformer requires \'ReaImGui\' 0.9.3+ (install from ReaPack)\n')
  canStart = false
end

package.path = r.ImGui_GetBuiltinPath() .. '/?.lua'
local ImGui = require 'imgui' '0.9.3'
if canStart and not ImGui then
  r.ShowConsoleMsg('MIDI Transformer requires \'ReaImGui\' 0.9.3+ (install from ReaPack)\n')
  canStart = false
end

-- local imGuiPath = r.GetResourcePath()..'/Scripts/ReaTeam Extensions/API/imgui.lua'
-- if canStart and not fileExists(imGuiPath) then
--   r.ShowConsoleMsg('MIDI Transformer requires \'ReaImGui\' 0.8+ (install from ReaPack)\n')
--   canStart = false
-- end

-- if not r.APIExists('JS_Mouse_GetState') then
--   r.ShowConsoleMsg('MIDI Transformer appreciates the presence of the \'js_ReaScriptAPI\' extension (install from ReaPack)\n')
-- end

local canReveal = true

if canStart and not r.APIExists('CF_LocateInExplorer') then
  r.ShowConsoleMsg('MIDI Transformer appreciates the presence of the SWS extension (install from ReaPack)\n')
  canReveal = false
end

if not canStart then return end

local scriptID = 'sockmonkey72_Transformer'

local ctx = ImGui.CreateContext(scriptID)
ImGui.SetConfigVar(ctx, ImGui.ConfigVar_DockingWithShift, 1)

local iconPath = scriptPath .. (inTransformerFolder and 'icons/' or 'Transformer/icons/')
local GearImage = ImGui.CreateImage(iconPath .. 'gear_40031.png')
if GearImage then ImGui.Attach(ctx, GearImage) end
local UndoImage = ImGui.CreateImage(iconPath .. 'left-arrow_9144323.png')
if UndoImage then ImGui.Attach(ctx, UndoImage) end
local RedoImage = ImGui.CreateImage(iconPath .. 'right-arrow_9144322.png')
if RedoImage then ImGui.Attach(ctx, RedoImage) end
local FocusImage = ImGui.CreateImage(iconPath .. 'focus.png')
if FocusImage then ImGui.Attach(ctx, FocusImage) end

-----------------------------------------------------------------------------
----------------------------- GLOBAL VARS -----------------------------------

local showConsoles = false

local viewPort

-- preset path: determine how many dirs to go up based on script location
-- in Transformer/ (dev): go 2 levels up to sockmonkey72 Scripts/
-- in MIDI Editor/ (deploy): go 1 level up to sockmonkey72 Scripts/
local presetPath = debug.getinfo(1, 'S').source:match [[^@?(.*[\/])[^\/]-$]]
if presetPath:match('[/\\]Transformer[/\\]?$') then
  -- dev: script in Transformer/, go up 2 levels
  presetPath = presetPath:gsub('(.*[/\\]).*[/\\].*[/\\]$', '%1Transformer Presets')
else
  -- deploy: script in MIDI Editor/, go up 1 level
  presetPath = presetPath:gsub('(.*[/\\]).*[/\\]$', '%1Transformer Presets')
end

local scriptPrefix = 'Xform_'
local scriptPrefix_Empty = '<no prefix>'
local presetExt = '.tfmrPreset'
local quantPresetExt = '.quantPreset'
local presetSubPath
local restoreLastState = false
local focusWhenDone = false

local CANONICAL_FONTSIZE_LARGE = 13
local FONTSIZE_LARGE = 13
local FONTSIZE_SMALL = 11
local FONTSIZE_SMALLER = 9
local DEFAULT_WIDTH = 68 * FONTSIZE_LARGE
local DEFAULT_HEIGHT = 40 * FONTSIZE_LARGE
local DEFAULT_ITEM_WIDTH = 70

local winHeight

local canonicalFont = ImGui.CreateFont(fontStyle, CANONICAL_FONTSIZE_LARGE)
ImGui.Attach(ctx, canonicalFont)

local inputFlag = ImGui.InputTextFlags_AutoSelectAll

local PAREN_COLUMN_WIDTH = 20

local windowInfo
local fontInfo

local canonicalFontWidth

local currentFontWidth
local currentFrameHeight
local currentFrameHeightEx
local framePaddingX, framePaddingY

local updateItemBoundsOnEdit = true

local canvasScale = 1.0
local fontWidScale = 1.0

local function scaled(num)
  return num * canvasScale * fontWidScale
end

local DEFAULT_TITLEBAR_TEXT = 'Transformer'
local titleBarText = DEFAULT_TITLEBAR_TEXT
local focusKeyboardHere

local disabledAutoOverlap = false
local dockID = 0

local findConsoleText = ''
local actionConsoleText = ''

local presetTable = {}
local presetFolders = {}
local presetLabel = ''
local presetIsEdited = false
local presetInputVisible = false
local presetInputDoesScript = false
local presetNotesBuffer = ''
local presetNotesViewEditor = false
local justChanged = false
local filterPresetsBuffer = ''
local folderNameTextBuffer = ''
local inNewFolderDialog = false
local newFolderParentPath = ''

local scriptWritesMainContext = true
local scriptWritesMIDIContexts = true
local scriptIgnoreSelectionInArrangeView = true
local scriptOptionsOpen = false
local refocusField = false
local refocusOnNextIteration = false

local presetNameTextBuffer = ''
local inOKDialog = false
local statusMsg = ''
local statusTime = nil
local statusContext = 0

local findParserError = ''

local refocusInput = false

local metricLastUnit = 3 -- 1/16 in findMetricGridParam1Entries
local musicalLastUnit = 3 -- 1/16 in findMetricGridParam1Entries
local metricLastBarRestart = false

local isClosing = false

local lastSelectedRowType
local selectedFindRow = 0
local selectedActionRow = 0

local showTimeFormatColumn = false

local defaultFindRow
local defaultActionRow

local inTextInput = false

-- Quantize child window state
local showQuantizeConfig = false
local quantizeWorkingParams = nil
local grooveErrorMessage = nil  -- inline error for groove loading

-- groove browser state (shared with child window)
local grooveBrowserState = {
  rgtRootPath = nil,
  rgtSubPath = nil,
  midiRootPath = nil,
  midiSubPath = nil
}

-- initialize from ExtState
local function initGrooveBrowserState()
  tg.initCache() -- ensure cache populated (perf)
  local defaultRgtPath = tg.cache.resourcePath .. '/Data/Grooves'
  if not tg.dirExists(defaultRgtPath) then
    defaultRgtPath = tg.cache.resourcePath .. '/Grooves'
  end
  if tg.dirExists(defaultRgtPath) then
    grooveBrowserState.rgtRootPath = defaultRgtPath
  end

  if r.HasExtState('sockmonkey72_TransformerQuantize', 'rgtRootPath') then
    local val = r.GetExtState('sockmonkey72_TransformerQuantize', 'rgtRootPath')
    if val ~= '' and tg.dirExists(val) then grooveBrowserState.rgtRootPath = val end
  end
  if r.HasExtState('sockmonkey72_TransformerQuantize', 'rgtSubPath') then
    local val = r.GetExtState('sockmonkey72_TransformerQuantize', 'rgtSubPath')
    if val ~= '' and tg.dirExists(val) then grooveBrowserState.rgtSubPath = val end
  end
  if r.HasExtState('sockmonkey72_TransformerQuantize', 'midiRootPath') then
    local val = r.GetExtState('sockmonkey72_TransformerQuantize', 'midiRootPath')
    if val ~= '' and tg.dirExists(val) then grooveBrowserState.midiRootPath = val end
  end
  if r.HasExtState('sockmonkey72_TransformerQuantize', 'midiSubPath') then
    local val = r.GetExtState('sockmonkey72_TransformerQuantize', 'midiSubPath')
    if val ~= '' and tg.dirExists(val) then grooveBrowserState.midiSubPath = val end
  end
end

-- groove helpers for quantize UI (use shared implementations)
local function parseMIDIGrooveWrapper(filepath, opts)
  local thresholdModes = { [0] = 'ticks', [1] = 'ms', [2] = 'percent' }
  local coalesceModes = { [0] = 'first', [1] = 'loudest' }
  return mgdefs.parseMIDIGroove(filepath, {
    threshold = opts.threshold or 10,
    thresholdMode = thresholdModes[opts.thresholdMode or 1] or 'ms',
    coalescingMode = coalesceModes[opts.coalesceMode or 0] or 'first'
  })
end

local grooveHelpers = {
  enumerateGrooveFiles = tg.enumerateGrooveFiles,
  parseGrooveFile = function(fp) return mgdefs.parseGrooveFile(fp) end,
  parseMIDIGroove = parseMIDIGrooveWrapper
}

-- should be global
NewHasTable = false

-- local focuswait
-- local wantsRecede -- = tonumber(r.GetExtState('sm72_CreateCrossfade', 'ConfigWantsRecede'))
-- wantsRecede = (not wantsRecede or wantsRecede ~= 0) and 1 or 0

-- local function reFocus()
--   focuswait = 5
-- end

-----------------------------------------------------------------------------
----------------------------- GLOBAL FUNS -----------------------------------

local function doUpdate(action)
  local updateState = tx.update(action, restoreLastState)
  if updateState then
    local lastState = {
      state = updateState,
      presetSubPath = presetSubPath,
      presetName = presetNameTextBuffer
    }
    r.SetExtState(scriptID, 'lastState', tg.base64encode(tg.serialize(lastState)), true)
  end
  presetIsEdited = true
end

local function doFindUpdate()
  doUpdate()
end

local function doActionUpdate()
  doUpdate(true)
end

local bitFieldCallback = ImGui.CreateFunctionFromEEL([[
  (EventChar < '0' || EventChar > '9') ? EventChar = 0
    : EventChar != '0' ? EventChar = '1'
    : EventChar = '0';
]])

local numbersOnlyCallback = ImGui.CreateFunctionFromEEL([[
  (EventChar < '0' || EventChar > '9') && EventChar != '-' ? EventChar = 0;
]])

local numbersOrNoteNameCallback = ImGui.CreateFunctionFromEEL([[
  (EventChar < '0' || EventChar > '9')
  && EventChar != '-'
  && !(EventChar >= 'A' && EventChar <= 'G')
  && !(EventChar >= 'a' && EventChar <= 'g')
  && EventChar != '#'
  ? EventChar = 0;
]])

local timeFormatOnlyCallback = ImGui.CreateFunctionFromEEL([[
  (EventChar < '0' || EventChar > '9')
    && EventChar != '-'
    && EventChar != ':'
    && EventChar != '.'
    && EventChar != 't'
  ? EventChar = 0;
]])

ImGui.Attach(ctx, bitFieldCallback)
ImGui.Attach(ctx, numbersOnlyCallback)
ImGui.Attach(ctx, numbersOrNoteNameCallback)
ImGui.Attach(ctx, timeFormatOnlyCallback)

local function positionModalWindow(yOff, yScale)
  local winWid = 4 * DEFAULT_ITEM_WIDTH * canvasScale
  local winHgt = currentFrameHeight * (5 * (yScale and yScale or 1))
  ImGui.SetNextWindowSize(ctx, winWid, winHgt)
  local winPosX, winPosY = ImGui.Viewport_GetPos(viewPort)
  local winSizeX, winSizeY = ImGui.Viewport_GetSize(viewPort)
  local okPosX = winPosX + (winSizeX / 2.) - (winWid / 2.)
  local okPosY = winPosY + (winSizeY / 2.) - (winHgt / 2.) + (yOff and yOff or 0)
  if okPosY + winHgt > windowInfo.top + windowInfo.height then
    okPosY = okPosY - ((windowInfo.top + windowInfo.height) - (okPosY + winHgt))
  end
  ImGui.SetNextWindowPos(ctx, okPosX, okPosY)
  --ImGui.SetNextWindowPos(ctx, ImGui.GetMousePos(ctx))
end

-- render widget definitions returned by type's renderUI
local function renderTypeWidgets(widgets)
  if not widgets then return false end
  local changed = false
  for i, def in ipairs(widgets) do
    if i > 1 then ImGui.SameLine(ctx) end

    if def.widget == 'text' then
      local retval, buf = ImGui.InputText(ctx, '##typeText' .. i, def.value or '', def.flags or 0, def.callback)
      if retval and ImGui.IsItemDeactivatedAfterEdit(ctx) then
        if def.onChange then def.onChange(buf) end
        inTextInput = false
        changed = true
      elseif retval then inTextInput = true
      end
    elseif def.widget == 'button' then
      if ImGui.Button(ctx, def.label or 'Button') then
        if def.onClick then def.onClick() end
      end
    elseif def.widget == 'combo' then
      ImGui.SetNextItemWidth(ctx, def.width or 150)
      local rv, val = ImGui.Combo(ctx, '##' .. (def.label or 'combo'), def.value or 0, def.items or '')
      if rv and def.onChange then
        def.onChange(val)
        changed = true
      end
    elseif def.widget == 'slider' then
      ImGui.SetNextItemWidth(ctx, def.width or 150)
      local rv, val = ImGui.SliderInt(ctx, '##' .. (def.label or 'slider'), def.value or 0, def.min or 0, def.max or 100, def.format or '%d')
      if rv and def.onChange then
        def.onChange(val)
        changed = true
      end
    elseif def.widget == 'checkbox' then
      local rv, val = ImGui.Checkbox(ctx, def.label or '', def.value or false)
      if rv and def.onChange then
        def.onChange(val)
        changed = true
      end
    end
  end
  return changed
end

local function renderQuantizeChildWindow()
  if not showQuantizeConfig then return end

  -- get current action row
  local actionRows = tx.actionRowTable()
  local currentRow = actionRows[selectedActionRow]
  if not currentRow then
    showQuantizeConfig = false
    return
  end

  -- check if still a Quantize action
  local _, _, _, currentActionTarget = tx.actionTabsFromTarget(currentRow)
  if not currentActionTarget or not currentActionTarget.quantize then
    showQuantizeConfig = false
    return
  end

  -- position modal window (centered on parent)
  local childW, childH = 355, 520
  local winPosX, winPosY = ImGui.Viewport_GetPos(viewPort)
  local winSizeX, winSizeY = ImGui.Viewport_GetSize(viewPort)
  ImGui.SetNextWindowPos(ctx, winPosX + (winSizeX / 2) - (childW / 2),
                              winPosY + (winSizeY / 2) - (childH / 2))
  ImGui.SetNextWindowSize(ctx, childW, childH)

  -- open popup if not already open
  if not ImGui.IsPopupOpen(ctx, 'Quantize Configuration') then
    ImGui.OpenPopup(ctx, 'Quantize Configuration')
  end

  local popupVisible, popupOpen = ImGui.BeginPopupModal(ctx, 'Quantize Configuration', true,
      ImGui.WindowFlags_NoResize | ImGui.WindowFlags_NoMove)

  -- X button clicked
  if not popupOpen then
    quantizeWorkingParams = nil
    showQuantizeConfig = false
  end

  if popupVisible then
    -- initialize working params if needed
    if not quantizeWorkingParams then
      quantizeWorkingParams = currentRow.quantizeParams and tg.tableCopy(currentRow.quantizeParams) or quantizeUI.defaultParams()
    end

    -- render the UI
    local _, inputDeactivated = quantizeUI.render(ctx, ImGui, quantizeWorkingParams, {
      hideScope = true,  -- Transformer handles scope via find rows
      inlineSettingsTarget = true,  -- Settings + Target on same row
      itemWidth = 275,  -- match standalone width
      labelWidth = 65,
      grooveHelpers = grooveHelpers,
      grooveBrowserState = grooveBrowserState,
      grooveErrorMessage = grooveErrorMessage,
      r = r  -- reaper alias
    })

    ImGui.Spacing(ctx)
    ImGui.Separator(ctx)
    ImGui.Spacing(ctx)

    -- OK/Cancel buttons
    local buttonWidth = 80
    local startX = ImGui.GetCursorPosX(ctx)
    local availWidth = ImGui.GetContentRegionAvail(ctx)
    ImGui.SetCursorPosX(ctx, startX + (availWidth - buttonWidth * 2 - 10) / 2)

    if ImGui.Button(ctx, 'OK', buttonWidth, 0) then
      -- save working params to action row
      currentRow.quantizeParams = tg.tableCopy(quantizeWorkingParams)
      quantizeWorkingParams = nil
      showQuantizeConfig = false
      doActionUpdate()
      ImGui.CloseCurrentPopup(ctx)
    end

    ImGui.SameLine(ctx)

    if ImGui.Button(ctx, 'Cancel', buttonWidth, 0) then
      -- discard working params
      quantizeWorkingParams = nil
      showQuantizeConfig = false
      ImGui.CloseCurrentPopup(ctx)
    end

    -- keyboard shortcuts (only when no input field active or just deactivated)
    if ImGui.IsWindowFocused(ctx, ImGui.FocusedFlags_RootAndChildWindows)
       and not ImGui.IsAnyItemActive(ctx)
       and not inputDeactivated then
      if ImGui.IsKeyPressed(ctx, ImGui.Key_Enter) or ImGui.IsKeyPressed(ctx, ImGui.Key_KeypadEnter) then
        currentRow.quantizeParams = tg.tableCopy(quantizeWorkingParams)
        quantizeWorkingParams = nil
        showQuantizeConfig = false
        doActionUpdate()
        ImGui.CloseCurrentPopup(ctx)
      end
      if ImGui.IsKeyPressed(ctx, ImGui.Key_Escape) then
        quantizeWorkingParams = nil
        showQuantizeConfig = false
        ImGui.CloseCurrentPopup(ctx)
      end
    end

    ImGui.EndPopup(ctx)
  end
end

local function addFindRow(idx, row)
  local findRowTable = tx.findRowTable()
  idx = (idx and idx ~= 0) and idx or #findRowTable+1

  if not row then
    if defaultFindRow then
      if tx.processFindMacro(defaultFindRow) then
        selectedFindRow = idx
        lastSelectedRowType = 0 -- Find
        return
      else
        defaultFindRow = ''
      end
    end

    row = tx.FindRow()
    for k, v in ipairs(tx.findTargetEntries) do
      if v.notation == '$type' then
        row.targetEntry = k
        break
      end
    end
  end

  table.insert(findRowTable, idx, row)
  selectedFindRow = idx
  lastSelectedRowType = 0 -- Find
  doFindUpdate()
end

local function removeFindRow()
  local findRowTable = tx.findRowTable()
  if selectedFindRow ~= 0 then
    table.remove(findRowTable, selectedFindRow) -- shifts
    selectedFindRow = selectedFindRow <= #findRowTable and selectedFindRow or #findRowTable
    doFindUpdate()
  end
end

-- TODO: move these to Lib or Extra
local function setupRowFormat(row, condOpTab)
  local isFind = row:is_a(tx.FindRow)

  local target = isFind and tx.findTargetEntries[row.targetEntry] or tx.actionTargetEntries[row.targetEntry]
  local condOp = condOpTab[isFind and row.conditionEntry or row.operationEntry]
  local paramTypes = tx.getParamTypesForRow(row, target, condOp)
  local isEveryN = condOp.everyn
  local isNewMIDIEvent = condOp.newevent
  local isMetric = condOp.metricgrid or (condOp.split and condOp.split[1].metricgrid) -- metric/musical only allowed as param1
  local isMusical = condOp.musical or (condOp.split and condOp.split[1].musical)
  local isParam3 = condOp.param3
  local isEventSelector = condOp.eventselector or (condOp.split and condOp.split[1].eventselector)

  -- ensure that there are no lingering tables
  row.mg = nil
  row.evn = nil
  row.nme = nil
  row.evsel = nil
  row.params[3] = nil

  for i = 1, 2 do
    if condOp.split and condOp.split[i].default then
      local menuEntry
      row.params[i].textEditorStr = tostring(condOp.split[i].default) -- hack
      if paramTypes[i] == gdefs.PARAM_TYPE_MENU then
        menuEntry = tonumber(row.params[i].textEditorStr)
      end
      row.params[i].menuEntry = menuEntry and menuEntry or 1
    else
      row.params[i].textEditorStr = '0'
      row.params[i].menuEntry = 1
    end
    row.params[i].percentVal = nil
    row.params[i].editorType = nil
  end

  if isMetric or isMusical then
    local data = {}
    data.isMetric = isFind and isMetric or false
    data.metricLastUnit = metricLastUnit
    data.musicalLastUnit = musicalLastUnit
    data.metricLastBarRestart = metricLastBarRestart
    tx.makeDefaultMetricGrid(row, data)
    if row.mg then row.mg.showswing = condOp.showswing or (condOp.split and condOp.split[1].showswing) end
    if row.mg then row.mg.showround = condOp.showround or (condOp.split and condOp.split[1].showround) end
  elseif isEveryN then
    tx.makeDefaultEveryN(row)
  elseif isNewMIDIEvent then
    tx.makeDefaultNewMIDIEvent(row)
  elseif isParam3 then
    tx.makeParam3(row)
  elseif isEventSelector then
    tx.makeDefaultEventSelector(row)
  end

  local p1 = gdefs.DEFAULT_TIMEFORMAT_STRING
  local p2 = gdefs.DEFAULT_TIMEFORMAT_STRING

  if target.notation == '$length' then
    p1 = gdefs.DEFAULT_LENGTHFORMAT_STRING
    p2 = gdefs.DEFAULT_LENGTHFORMAT_STRING
  end

  if paramTypes[1] == gdefs.PARAM_TYPE_TIMEDUR then p1 = gdefs.DEFAULT_LENGTHFORMAT_STRING end
  if paramTypes[2] == gdefs.PARAM_TYPE_TIMEDUR then p2 = gdefs.DEFAULT_LENGTHFORMAT_STRING end

  row.params[1].timeFormatStr = p1
  row.params[2].timeFormatStr = p2
end

local function addActionRow(idx, row)
  local actionRowTable = tx.actionRowTable()
  idx = (idx and idx ~= 0) and idx or #actionRowTable+1

  if not row then
    if defaultActionRow then
      if tx.processActionMacro(defaultActionRow) then
        selectedActionRow = idx
        lastSelectedRowType = 1
        return
      else
        defaultActionRow = ''
      end
    end

    row = tx.ActionRow()
    setupRowFormat(row, tx.actionTabsFromTarget(row))
  end

  table.insert(actionRowTable, idx, row)
  selectedActionRow = idx
  lastSelectedRowType = 1
  doActionUpdate()
end

local function removeActionRow()
  local actionRowTable = tx.actionRowTable()
  if selectedActionRow ~= 0 then
    table.remove(actionRowTable, selectedActionRow) -- shifts
    selectedActionRow = selectedActionRow <= #actionRowTable and selectedActionRow or #actionRowTable
    lastSelectedRowType = 1
    doActionUpdate()
  end
end

local function overrideEditorType(row, target, condOp, paramTypes, idx)
  local has14bit, hasOther = tx.check14Bit(paramTypes[idx])
  if condOp.bitfield or (condOp.split and condOp.split[idx].bitfield) then
    tx.setEditorTypeForRow(row, idx, gdefs.EDITOR_TYPE_BITFIELD)
  elseif not (paramTypes[idx] == gdefs.PARAM_TYPE_INTEDITOR or paramTypes[idx] == gdefs.PARAM_TYPE_FLOATEDITOR)
    or (condOp.norange or (condOp.split and condOp.split[idx].norange))
    or (condOp.nooverride or (condOp.split and condOp.split[idx].nooverride))
  then
    tx.setEditorTypeForRow(row, idx, nil)
  elseif target.notation == '$velocity' or target.notation == '$relvel' then
    if condOp.bipolar or (condOp.split and condOp.split[idx].bipolar) then
      tx.setEditorTypeForRow(row, idx, gdefs.EDITOR_TYPE_7BIT_BIPOLAR)
    elseif target.notation == '$velocity' and not condOp.fullrange then
      tx.setEditorTypeForRow(row, idx, gdefs.EDITOR_TYPE_7BIT_NOZERO)
    else
      tx.setEditorTypeForRow(row, idx, gdefs.EDITOR_TYPE_7BIT)
    end
  elseif has14bit then
    if condOp.bipolar or (condOp.split and condOp.split[idx].bipolar) then
      tx.setEditorTypeForRow(row, idx, hasOther and gdefs.EDITOR_TYPE_PERCENT_BIPOLAR or gdefs.EDITOR_TYPE_PITCHBEND_BIPOLAR)
    else
      tx.setEditorTypeForRow(row, idx, hasOther and gdefs.EDITOR_TYPE_PERCENT or gdefs.EDITOR_TYPE_PITCHBEND)
    end
  elseif target.notation ~= '$position'
    and target.notation ~= '$length'
    and target.notation ~= '$channel'
  then
    if condOp.bipolar or (condOp.split and condOp.split[idx].bipolar) then
      tx.setEditorTypeForRow(row, idx, gdefs.EDITOR_TYPE_7BIT_BIPOLAR)
    else
      tx.setEditorTypeForRow(row, idx, gdefs.EDITOR_TYPE_7BIT)
    end
  else
    tx.setEditorTypeForRow(row, idx, nil)
  end
end

local function overrideEditorTypeForAllRows()
  local rows = tx.findRowTable()
  for _, row in ipairs(rows) do
    local _, _, _, currentFindTarget, currentFindCondition = tx.findTabsFromTarget(row)
    local paramTypes = tx.getParamTypesForRow(row, currentFindTarget, currentFindCondition)
    overrideEditorType(row, currentFindTarget, currentFindCondition, paramTypes, 1)
    overrideEditorType(row, currentFindTarget, currentFindCondition, paramTypes, 2)
    if currentFindCondition.param3 then
      overrideEditorType(row, currentFindTarget, currentFindCondition, paramTypes, 3)
    end
  end
  rows = tx.actionRowTable()
  for _, row in ipairs(rows) do
    local _, _, _, currentActionTarget, currentActionOperation = tx.actionTabsFromTarget(row)
    local paramTypes = tx.getParamTypesForRow(row, currentActionTarget, currentActionOperation)
    overrideEditorType(row, currentActionTarget, currentActionOperation, paramTypes, 1)
    overrideEditorType(row, currentActionTarget, currentActionOperation, paramTypes, 2)
    if currentActionOperation.param3 then
      overrideEditorType(row, currentActionTarget, currentActionOperation, paramTypes, 3)
    end
  end
end

local function handleExtState()
  local state

  state = r.GetExtState(scriptID, 'defaultFindRow')
  if tg.isValidString(state) then
    defaultFindRow = state
  end

  state = r.GetExtState(scriptID, 'defaultActionRow')
  if tg.isValidString(state) then
    defaultActionRow = state
  end

  state = r.GetExtState(scriptID, 'scriptWritesMainContext')
  if tg.isValidString(state) then
    scriptWritesMainContext = tonumber(state) == 1 and true or false
  end

  state = r.GetExtState(scriptID, 'scriptWritesMIDIContexts')
  if tg.isValidString(state) then
    scriptWritesMIDIContexts = tonumber(state) == 1 and true or false
  end

  state = r.GetExtState(scriptID, 'updateItemBoundsOnEdit')
  if tg.isValidString(state) then
    updateItemBoundsOnEdit = state == '1' and true or false
    tx.setUpdateItemBoundsOnEdit(updateItemBoundsOnEdit)
  end

  if r.HasExtState(scriptID, 'scriptPrefix') then
    state = r.GetExtState(scriptID, 'scriptPrefix')
    scriptPrefix = (state and state ~= scriptPrefix_Empty) and state or ''
  end

  state = r.GetExtState(scriptID, 'notesInChord')
  if tg.isValidString(state) then
    tg.setNotesInChord(tonumber(state))
  end

  state = r.GetExtState(scriptID, 'restoreLastState')
  if tg.isValidString(state) then
    restoreLastState = tonumber(state) == 1 and true or false
    if restoreLastState then
      state = r.GetExtState(scriptID, 'lastState')
      if tg.isValidString(state) then
        local presetStateStr = tg.base64decode(state)
        if tg.isValidString(presetStateStr) then
          local lastState = tg.deserialize(presetStateStr)
          if lastState then
            if lastState.state then
              presetNameTextBuffer = lastState.presetName
              presetLabel = string.gsub(presetNameTextBuffer, '%.tfmrPreset', '')
              presetIsEdited = true
              if tg.dirExists(lastState.presetSubPath) then presetSubPath = lastState.presetSubPath end
              presetNotesBuffer = tx.loadPresetFromTable(lastState.state)
              overrideEditorTypeForAllRows()
              doActionUpdate()
            end
          end
        end
      end
    end
  end

  if r.HasExtState(scriptID, 'focusWhenDone') then
    state = r.GetExtState(scriptID, 'focusWhenDone')
    focusWhenDone = tonumber(state) == 1 and true or false
  end
end

local _, _, sectionID, commandID = r.get_action_context()

local function prepRandomShit()
  r.set_action_options(1)
  r.SetToggleCommandState(sectionID, commandID, 1)
  r.RefreshToolbar2(sectionID, commandID)

  handleExtState()
end

local function shutdown()
  r.SetToggleCommandState(sectionID, commandID, 0)
  r.RefreshToolbar2(sectionID, commandID)
end

local function gooseAutoOverlap()
  -- r.SetToggleCommandState(sectionID, 40681, 0) -- this doesn't work
  r.MIDIEditor_OnCommand(r.MIDIEditor_GetActive(), 40681) -- but this does
  disabledAutoOverlap = not disabledAutoOverlap
end

local function processBaseFontUpdate(baseFontSize)

  if not baseFontSize then return FONTSIZE_LARGE end

  baseFontSize = math.floor(baseFontSize)
  if baseFontSize < 10 then baseFontSize = 10
  elseif baseFontSize > 48 then baseFontSize = 48
  end

  if baseFontSize == FONTSIZE_LARGE then return FONTSIZE_LARGE end

  FONTSIZE_LARGE = baseFontSize
  FONTSIZE_SMALL = math.floor(baseFontSize * (11/13))
  FONTSIZE_SMALLER = math.floor(baseFontSize * (9/13))
  fontInfo.largeDefaultSize = FONTSIZE_LARGE
  fontInfo.smallDefaultSize = FONTSIZE_SMALL
  fontInfo.smallerDefaultSize = FONTSIZE_SMALLER

  windowInfo.defaultWidth = 68 * fontInfo.largeDefaultSize
  windowInfo.defaultHeight = 40 * fontInfo.smallDefaultSize

  windowInfo.width = windowInfo.defaultWidth -- * canvasScale
  windowInfo.height = windowInfo.defaultHeight -- * canvasScale
  windowInfo.wantsResize = true

  return FONTSIZE_LARGE
end

local function prepWindowAndFont()
  windowInfo = {
    defaultWidth = DEFAULT_WIDTH,
    defaultHeight = DEFAULT_HEIGHT,
    width = DEFAULT_WIDTH,
    height = DEFAULT_HEIGHT,
    left = 100,
    top = 100,
    wantsResize = false,
    wantsResizeUpdate = false
  }

  fontInfo = {
    large = ImGui.CreateFont(fontStyle, FONTSIZE_LARGE), largeSize = FONTSIZE_LARGE, largeDefaultSize = FONTSIZE_LARGE,
    small = ImGui.CreateFont(fontStyle, FONTSIZE_SMALL), smallSize = FONTSIZE_SMALL, smallDefaultSize = FONTSIZE_SMALL,
    smaller = ImGui.CreateFont(fontStyle, FONTSIZE_SMALLER), smallerSize = FONTSIZE_SMALLER, smallerDefaultSize = FONTSIZE_SMALLER
  }
  ImGui.Attach(ctx, fontInfo.large)
  ImGui.Attach(ctx, fontInfo.small)
  ImGui.Attach(ctx, fontInfo.smaller)

  processBaseFontUpdate(tonumber(r.GetExtState(scriptID, 'baseFont')))
end

local function moveFindRowUp()
  local index = selectedFindRow
  if index > 1 then
    local rows = tx.findRowTable()
    local tmp = rows[index - 1]
    rows[index - 1] = rows[index]
    rows[index] = tmp
    selectedFindRow = index - 1
    doFindUpdate()
  end
end

local function moveFindRowDown()
  local index = selectedFindRow
  local rows = tx.findRowTable()
  if index < #rows then
    local tmp = rows[index + 1]
    rows[index + 1] = rows[index]
    rows[index] = tmp
    selectedFindRow = index + 1
    doFindUpdate()
  end
end

local function moveActionRowUp()
  local index = selectedActionRow
  if index > 1 then
    local rows = tx.actionRowTable()
    local tmp = rows[index - 1]
    rows[index - 1] = rows[index]
    rows[index] = tmp
    selectedActionRow = index - 1
    doActionUpdate()
  end
end

local function moveActionRowDown()
  local index = selectedActionRow
  local rows = tx.actionRowTable()
  if index < #rows then
    local tmp = rows[index + 1]
    rows[index + 1] = rows[index]
    rows[index] = tmp
    selectedActionRow = index + 1
    doActionUpdate()
  end
end

local function enableDisableFindRow()
  local index = selectedFindRow
  local rows = tx.findRowTable()
  if index > 0 and index <= #rows then
    rows[index].disabled = not rows[index].disabled and true or false
    doFindUpdate()
  end
end

local function enableDisableActionRow()
  local index = selectedActionRow
  local rows = tx.actionRowTable()
  if index > 0 and index <= #rows then
    rows[index].disabled = not rows[index].disabled and true or false
    doActionUpdate()
  end
end

local function setPresetNotesBuffer(buf)
  presetNotesBuffer = buf
  tx.setPresetNotesBuffer(presetNotesBuffer)
end

local function importQuantizePreset(filepath)
  local f = io.open(filepath, 'r')
  if not f then return nil, 'Failed to open file' end

  local content = f:read('*all')
  f:close()

  local preset = tg.deserialize(content)
  if not preset then return nil, 'Failed to deserialize' end

  if not preset.quantizeUI then
    return nil, 'Not a valid .quantPreset file'
  end

  return preset.quantizeUI
end

local function endPresetLoad(pLabel, notes, ignoreSelectInArrange)
  overrideEditorTypeForAllRows()
  presetNameTextBuffer = pLabel
  setPresetNotesBuffer(notes and notes or '')
  scriptIgnoreSelectionInArrangeView = ignoreSelectInArrange
  doActionUpdate()
end

-----------------------------------------------------------------------------
-------------------------------- SHORTCUTS ----------------------------------

local function checkShortcuts()
  if not ImGui.IsWindowFocused(ctx, ImGui.FocusedFlags_RootAndChildWindows) or ImGui.IsAnyItemActive(ctx) then return end

  -- attempts to suss out the keyboard section focus fail for various reasons
  -- the amount of code required to check what the user clicks on when the script
  -- is running in the background is not commensurate to the task at hand, and it
  -- breaks if REAPER was in the background and then re-activated. anyway, to hell with it.
  -- I've asked for a new API to get the current section focus, if that shows up, can revisit this.

  -- fallback to old style, selective passthrough and that's it
  local keyMods = ImGui.GetKeyMods(ctx)
  local modKey = keyMods == ImGui.Mod_Ctrl
  local modShiftKey = keyMods == ImGui.Mod_Ctrl + ImGui.Mod_Shift
  local noMod = keyMods == 0

  local active = r.MIDIEditor_GetActive()
  active = active and active or 0

  if modKey and ImGui.IsKeyPressed(ctx, ImGui.Key_Z) then -- undo
    if active ~= 0 then
      r.MIDIEditor_OnCommand(active, 40013)
    else
      r.Main_OnCommandEx(40029, -1, 0)
    end
  elseif modShiftKey and ImGui.IsKeyPressed(ctx, ImGui.Key_Z) then -- redo
    if active ~= 0 then
      r.MIDIEditor_OnCommand(active, 40014)
    else
      r.Main_OnCommandEx(40030, -1, 0)
    end
  elseif noMod and ImGui.IsKeyPressed(ctx, ImGui.Key_Space) then -- play/pause
    if active ~= 0 then
      r.MIDIEditor_OnCommand(active, 40016)
    else
      r.Main_OnCommandEx(40073, -1, 0)
    end
  end
end

local function handleKeys(handledEscape)
  -- note that the mod is only captured if the window is explicitly focused
  -- with a click. not sure how to fix this yet. TODO
  -- local mods = ImGui.GetKeyMods(ctx)
  -- local shiftdown = mods & ImGui.Mod_Shift ~= 0

  -- current 'fix' is using the JS extension
  -- local mods = r.JS_Mouse_GetState(24) -- shift key
  -- local shiftdown = mods & 8 ~= 0
  -- local optdown = mods & 16 ~= 0
  -- local PPQCent = math.floor(PPQ * 0.01) -- for BBU conversion

  -- escape key kills our arrow key focus (skip if popup is open)
  if not handledEscape
    and not ImGui.IsPopupOpen(ctx, '', ImGui.PopupFlags_AnyPopupId + ImGui.PopupFlags_AnyPopupLevel)
    and ImGui.IsKeyPressed(ctx, ImGui.Key_Escape)
  then
    if focusKeyboardHere then focusKeyboardHere = nil
    else
      isClosing = true
      return
    end
  end

  local handledKey = false

  if not inTextInput
    and not ImGui.IsPopupOpen(ctx, '', ImGui.PopupFlags_AnyPopupId + ImGui.PopupFlags_AnyPopupLevel)
    and ImGui.IsKeyPressed(ctx, ImGui.Key_Backspace)
  then
    handledKey = true
    if lastSelectedRowType == 0 then removeFindRow()
    elseif lastSelectedRowType == 1 then removeActionRow()
    end
  end

  if not inTextInput
    and not ImGui.IsPopupOpen(ctx, '', ImGui.PopupFlags_AnyPopupId + ImGui.PopupFlags_AnyPopupLevel)
    and ImGui.GetKeyMods(ctx) == ImGui.Mod_Ctrl
  then
    if ImGui.IsKeyPressed(ctx, ImGui.Key_UpArrow) then
      handledKey = true
      if lastSelectedRowType == 0 then
        moveFindRowUp()
      elseif lastSelectedRowType == 1 then
        moveActionRowUp()
      end
    elseif ImGui.IsKeyPressed(ctx, ImGui.Key_DownArrow) then
      handledKey = true
      if lastSelectedRowType == 0 then
        moveFindRowDown()
      elseif lastSelectedRowType == 1 then
        moveActionRowDown()
      end
    elseif ImGui.IsKeyPressed(ctx, ImGui.Key_K) then
      handledKey = true
      if lastSelectedRowType == 0 then
        enableDisableFindRow()
      else
        enableDisableActionRow()
      end
    elseif ImGui.IsKeyPressed(ctx, ImGui.Key_Enter) then
      handledKey = true
      tx.processAction(true)
      if canReveal and focusWhenDone then
        r.SN_FocusMIDIEditor()
      end
    end
  end

  if not handledKey then
    checkShortcuts()
  end
end


-----------------------------------------------------------------------------
-------------------------------- THE GUTS -----------------------------------

local function windowFn()

  -- if wantsRecede ~= 0 and focuswait then
  --   focuswait = focuswait - 1
  --   if focuswait == 0 then
  --     r.SetCursorContext(0, nil)
  --     focuswait = nil
  --   end
  -- end

  -- if ImGui.IsMouseHoveringRect(ctx, windowInfo.left, windowInfo.top, windowInfo.left + windowInfo.width, windowInfo.top + windowInfo.height) then
  --   reFocus()
  -- else
  --   if not focuswait then focuswait = 5 end
  -- end

  ---------------------------------------------------------------------------
  --------------------------- BUNCH OF VARIABLES ----------------------------

  local vx, vy = ImGui.GetWindowPos(ctx)
  local handledEscape = false

  local hoverCol = ImGui.GetStyleColor(ctx, ImGui.Col_HeaderHovered)
  local hoverAlphaCol = (hoverCol &~ 0xFF) | 0x3F
  local activeCol = ImGui.GetStyleColor(ctx, ImGui.Col_HeaderActive)
  local activeAlphaCol = (activeCol &~ 0xFF) | 0x7F

  framePaddingX, framePaddingY = ImGui.GetStyleVar(ctx, ImGui.StyleVar_FramePadding)

  ---------------------------------------------------------------------------
  ------------------------------ INTERFACE FUNS -----------------------------

  local currentRect = {}

  local gearPopupLeft, undoRedoLeft

  local function MakeFocusME()
    if canReveal then
      ImGui.SetCursorPosX(ctx, gearPopupLeft)
      local ibSize = FONTSIZE_LARGE * canvasScale
      ImGui.ImageButton(ctx, 'focusME', FocusImage, ibSize, ibSize)
      if ImGui.IsItemHovered(ctx) and ImGui.IsMouseClicked(ctx, 0) then
        r.SN_FocusMIDIEditor()
      end
    end
  end

  local function MakeClearAll()
    ImGui.SameLine(ctx)
    ImGui.SetCursorPosX(ctx, undoRedoLeft - (DEFAULT_ITEM_WIDTH * 2) - (10 * canvasScale))
    ImGui.Button(ctx, 'Clear All', DEFAULT_ITEM_WIDTH * 1.5)
    if ImGui.IsItemHovered(ctx) and ImGui.IsMouseClicked(ctx, 0) then
      tg.setNotesInChord()
      tx.suspendUndo()
      tx.clearFindRows()
      selectedFindRow = 0
      tx.setCurrentFindScope(3)
      tx.setFindScopeFlags(0)
      tx.clearFindPostProcessingInfo()
      tx.clearActionRows()
      selectedActionRow = 0
      tx.setCurrentActionScope(1)
      tx.setCurrentActionScopeFlags(1)
      presetLabel = ''
      presetIsEdited = false
      presetNotesBuffer = ''
      tx.resumeUndo()
      doActionUpdate()
    end
  end

  local function MakeUndoRedo()
    ImGui.SameLine(ctx)
    ImGui.SetCursorPosX(ctx, gearPopupLeft - (DEFAULT_ITEM_WIDTH * 1) - (10 * canvasScale))

    local ibSize = FONTSIZE_LARGE * canvasScale

    undoRedoLeft = ImGui.GetCursorPosX(ctx)

    local hasUndo = tx.hasUndoSteps()
    local hasRedo = tx.hasRedoSteps()

    if not hasUndo then
      ImGui.BeginDisabled(ctx)
    end
    if ImGui.ImageButton(ctx, 'undo', UndoImage, ibSize, ibSize) then
      local undoState = tx.popUndo()
      if undoState then
        presetNotesBuffer = tx.loadPresetFromTable(undoState)
        overrideEditorTypeForAllRows()
        doActionUpdate()
      end
    end
    if not hasUndo then
      ImGui.EndDisabled(ctx)
    end

    ImGui.SameLine(ctx)

    if not hasRedo then
      ImGui.BeginDisabled(ctx)
    end
    if ImGui.ImageButton(ctx, 'redo', RedoImage, ibSize, ibSize) then
      local redoState = tx.popRedo()
      if redoState then
        presetNotesBuffer = tx.loadPresetFromTable(redoState)
        overrideEditorTypeForAllRows()
        doActionUpdate()
      end
    end
    if not hasRedo then
      ImGui.EndDisabled(ctx)
    end
  end

  local function MakeGearPopup()
    ImGui.SameLine(ctx)

    local ibSize = FONTSIZE_LARGE * canvasScale

    local x = ImGui.GetContentRegionMax(ctx)
    -- use cached framePaddingX (perf)
    ImGui.SetCursorPosX(ctx, x - ibSize - (framePaddingX * 2))

    ImGui.PushStyleColor(ctx, ImGui.Col_PopupBg, 0x333355FF)

    local wantsPop = false
    gearPopupLeft = ImGui.GetCursorPosX(ctx)
    if ImGui.ImageButton(ctx, 'gear', GearImage, ibSize, ibSize) then
      wantsPop = true
    end

    if wantsPop then
      ImGui.OpenPopup(ctx, 'gear menu')
    end

    if ImGui.BeginPopup(ctx, 'gear menu', ImGui.WindowFlags_NoMove) then
      if ImGui.IsKeyPressed(ctx, ImGui.Key_Escape) then -- and not IsOKDialogOpen() then
        ImGui.CloseCurrentPopup(ctx)
        handledEscape = true
      end
      local rv, v

      ImGui.BeginDisabled(ctx)
      ImGui.Text(ctx, 'Version ' .. versionStr)
      ImGui.Spacing(ctx)
      ImGui.Separator(ctx)
      ImGui.EndDisabled(ctx)

      -----------------------------------------------------------------------------
      ---------------------------------- BASE FONT --------------------------------

      ImGui.Spacing(ctx)

      ImGui.SetNextItemWidth(ctx, (DEFAULT_ITEM_WIDTH / 2) * canvasScale)
      rv, v = ImGui.InputText(ctx, 'Base Font Size', tostring(FONTSIZE_LARGE), inputFlag
                                                                     | ImGui.InputTextFlags_EnterReturnsTrue
                                                                     | ImGui.InputTextFlags_CharsDecimal)
      if rv then
        v = processBaseFontUpdate(tonumber(v))
        r.SetExtState(scriptID, 'baseFont', tostring(v), true)
        ImGui.CloseCurrentPopup(ctx)
      end

      ImGui.Spacing(ctx)
      ImGui.Separator(ctx)

      ImGui.Spacing(ctx)
      rv, v = ImGui.Checkbox(ctx, 'Update item bounds on edit', updateItemBoundsOnEdit)
      if rv then
        updateItemBoundsOnEdit = v
        r.SetExtState(scriptID, 'updateItemBoundsOnEdit', v and '1' or '0', true)
        tx.setUpdateItemBoundsOnEdit(updateItemBoundsOnEdit)
        -- ImGui.CloseCurrentPopup(ctx) -- feels weird if it closes, feels weird if it doesn't
      end

      ImGui.Spacing(ctx)
      ImGui.Separator(ctx)

      ImGui.Spacing(ctx)
      ImGui.SetNextItemWidth(ctx, DEFAULT_ITEM_WIDTH * 1.5)
      local defaultText = tg.isValidString(scriptPrefix) and scriptPrefix or scriptPrefix_Empty
      rv, v = ImGui.InputText(ctx, 'Script Prefix', defaultText, inputFlag | ImGui.InputTextFlags_EnterReturnsTrue)
      if rv then
        scriptPrefix = v == scriptPrefix_Empty and '' or v
        r.SetExtState(scriptID, 'scriptPrefix', v, true)
        ImGui.CloseCurrentPopup(ctx)
      end

      ImGui.Spacing(ctx)
      ImGui.Separator(ctx)

      ImGui.Spacing(ctx)
      rv, v = ImGui.Checkbox(ctx, 'Restore Previous State on Startup', restoreLastState)
      if rv then
        restoreLastState = v
        r.SetExtState(scriptID, 'restoreLastState', v and '1' or '0', true)
        if restoreLastState then
          doFindUpdate()
        else
          r.DeleteExtState(scriptID, 'lastState', true)
        end
        -- ImGui.CloseCurrentPopup(ctx) -- feels weird if it closes, feels weird if it doesn't
      end

      if canReveal then
        ImGui.Spacing(ctx)
        ImGui.Separator(ctx)

        ImGui.Spacing(ctx)
        rv, v = ImGui.Checkbox(ctx, 'Focus MIDI Editor after Operation', focusWhenDone)
        if rv then
          focusWhenDone = v
          r.SetExtState(scriptID, 'focusWhenDone', v and '1' or '0', true)
          if focusWhenDone then
            doFindUpdate()
          else
            r.DeleteExtState(scriptID, 'focusWhenDone', true)
          end
        end
      end

      ImGui.EndPopup(ctx)
    end
    ImGui.PopStyleColor(ctx)
  end

  local function updateCurrentRect()
    -- cache the positions to generate next box position
    currentRect.left, currentRect.top = ImGui.GetItemRectMin(ctx)
    currentRect.right, currentRect.bottom = ImGui.GetItemRectMax(ctx)
    currentRect.right = currentRect.right + scaled(20) -- add some spacing after the button
  end

  local function generateLabel(label)
    local ix, iy = currentRect.left, currentRect.top
    ImGui.PushFont(ctx, fontInfo.small)
    ImGui.PushStyleColor(ctx, ImGui.Col_Text, 0xFFFFFFEF)
    local tw, th = ImGui.CalcTextSize(ctx, label)
    -- use cached framePaddingX (perf)
    local fp = framePaddingX / 2
    local minx = ix + 2
    local miny = iy - ImGui.GetTextLineHeight(ctx) - 3
    ImGui.DrawList_AddRectFilled(ImGui.GetWindowDrawList(ctx), minx - fp, miny - fp, minx + tw + fp + 2, miny + th + fp + 1, 0xFFFFFF2F)
    minx = minx - vx
    miny = miny - vy
    ImGui.AlignTextToFramePadding(ctx)
    ImGui.SetCursorPos(ctx, minx + 1, miny - scaled(1.5))
    ImGui.Text(ctx, label)
    ImGui.PopStyleColor(ctx)
    ImGui.PopFont(ctx)
  end

  local function generateLabelOnLine(label, advance)
    local restoreY = ImGui.GetCursorPosY(ctx)
    if not advance then
      ImGui.SameLine(ctx)
    end
    updateCurrentRect()
    generateLabel(label)
    ImGui.SetCursorPosY(ctx, restoreY)
  end

  local function completionKeyPress()
    return ImGui.GetKeyMods(ctx) == ImGui.Mod_None
      and (ImGui.IsKeyPressed(ctx, ImGui.Key_Enter)
        or ImGui.IsKeyPressed(ctx, ImGui.Key_Tab)
        or ImGui.IsKeyPressed(ctx, ImGui.Key_KeypadEnter))
  end

  local function kbdEntryIsCompleted(retval)
    local complete = false
    local withKey = false
    if retval then
      if completionKeyPress() then
        complete = true
        withKey = true
      end
    end
    if not complete and not refocusField and ImGui.IsItemDeactivated(ctx) then
      complete = true
      if completionKeyPress() then
        withKey = true
      end
    end
    return complete, withKey
  end

  ---------------------------------------------------------------------------
  ------------------------------ TITLEBAR TEXT ------------------------------

  titleBarText = DEFAULT_TITLEBAR_TEXT

  ---------------------------------------------------------------------------
  --------------------------------- UTILITIES -------------------------------

  local function handleNewFolderCreationDialog(title, text)
    local rv = false
    local doOK = false

    ImGui.PushFont(ctx, fontInfo.large)
    ImGui.PushStyleColor(ctx, ImGui.Col_PopupBg, 0x333355FF)

    if inNewFolderDialog then
      positionModalWindow(currentFrameHeight / 2, 1.2)
      ImGui.OpenPopup(ctx, title)
    elseif folderNameTextBuffer:len() ~= 0
      and (ImGui.IsKeyPressed(ctx, ImGui.Key_Enter)
        or ImGui.IsKeyPressed(ctx, ImGui.Key_KeypadEnter))
    then
      rv = true
      doOK = true
    end

    if ImGui.BeginPopupModal(ctx, title, true, ImGui.WindowFlags_TopMost | ImGui.WindowFlags_NoMove) then
      if ImGui.IsKeyPressed(ctx, ImGui.Key_Escape) then
        ImGui.CloseCurrentPopup(ctx)
        handledEscape = true
        refocusInput = true
      end
      if ImGui.IsWindowAppearing(ctx) then ImGui.SetKeyboardFocusHere(ctx) end
      ImGui.Spacing(ctx)
      ImGui.Text(ctx, text)
      ImGui.Spacing(ctx)

      local retval, buf = ImGui.InputText(ctx, '##newfoldername', folderNameTextBuffer)
      folderNameTextBuffer = buf
      local complete, withKeys = kbdEntryIsCompleted(retval)
      if complete and withKeys then
        if folderNameTextBuffer:len() ~= 0 then
          doOK = true
        end
      end

      ImGui.Spacing(ctx)
      if ImGui.Button(ctx, 'Cancel') then
        ImGui.CloseCurrentPopup(ctx)
      end

      ImGui.SameLine(ctx)
      if ImGui.Button(ctx, 'OK') or doOK then
        rv = true
        ImGui.CloseCurrentPopup(ctx)
      end
      ImGui.SetItemDefaultFocus(ctx)

      ImGui.EndPopup(ctx)
    end
    ImGui.PopFont(ctx)
    ImGui.PopStyleColor(ctx)

    inNewFolderDialog = false

    return rv, folderNameTextBuffer
  end

  local function generateFindPostProcessingPopup()
    if ImGui.BeginPopup(ctx, 'findPostPocessingMenu', ImGui.WindowFlags_NoMove) then
      local deactivated
      if ImGui.IsKeyPressed(ctx, ImGui.Key_Escape) then
        ImGui.CloseCurrentPopup(ctx)
        handledEscape = true
      end
      local ppInfo = tx.getFindPostProcessingInfo()
      local ppFlags = ppInfo.flags
      local rv, sel, buf
      local changed

      rv, sel = ImGui.Checkbox(ctx, 'Retain first', ppFlags & tx.FIND_POSTPROCESSING_FLAG_FIRSTEVENT ~= 0)
      if rv then
        ppFlags = sel and (ppFlags | tx.FIND_POSTPROCESSING_FLAG_FIRSTEVENT) or (ppFlags & ~tx.FIND_POSTPROCESSING_FLAG_FIRSTEVENT)
        changed = true
      end
      ImGui.SameLine(ctx)
      ImGui.SetNextItemWidth(ctx, DEFAULT_ITEM_WIDTH * 0.75)
      rv, buf = ImGui.InputText(ctx, 'events beginning at offset##frontcount', tostring(ppInfo.front.count),
        ImGui.InputTextFlags_CallbackCharFilter, numbersOnlyCallback)
      if ImGui.IsItemDeactivated(ctx) then deactivated = true end
      if kbdEntryIsCompleted(rv) then
        ppInfo.front.count = tonumber(buf)
        if not ppInfo.front.count or ppInfo.front.count < 1 then ppInfo.front.count = 0 end
        changed = true
      end
      ImGui.SameLine(ctx)
      ImGui.SetNextItemWidth(ctx, DEFAULT_ITEM_WIDTH * 0.75)
      rv, buf = ImGui.InputText(ctx, 'from front##frontoffset', tostring(ppInfo.front.offset),
        ImGui.InputTextFlags_CallbackCharFilter, numbersOnlyCallback)
      if ImGui.IsItemDeactivated(ctx) then deactivated = true end
      if kbdEntryIsCompleted(rv) then
        ppInfo.front.offset = tonumber(buf)
        if not ppInfo.front.offset then ppInfo.front.offset = 0 end
        changed = true
      end

      rv, sel = ImGui.Checkbox(ctx, 'Retain last', ppFlags & tx.FIND_POSTPROCESSING_FLAG_LASTEVENT ~= 0)
      if rv then
        ppFlags = sel and (ppFlags | tx.FIND_POSTPROCESSING_FLAG_LASTEVENT) or (ppFlags & ~tx.FIND_POSTPROCESSING_FLAG_LASTEVENT)
        changed = true
      end
      ImGui.SameLine(ctx)
      ImGui.SetNextItemWidth(ctx, DEFAULT_ITEM_WIDTH * 0.75)
      rv, buf = ImGui.InputText(ctx, 'events beginning at offset##backcount', tostring(ppInfo.back.count),
        ImGui.InputTextFlags_CallbackCharFilter, numbersOnlyCallback)
      if ImGui.IsItemDeactivated(ctx) then deactivated = true end
      if kbdEntryIsCompleted(rv) then
        ppInfo.back.count = tonumber(buf)
        if not ppInfo.back.count or ppInfo.back.count < 1 then ppInfo.back.count = 1 end
        changed = true
      end
      ImGui.SameLine(ctx)
      ImGui.SetNextItemWidth(ctx, DEFAULT_ITEM_WIDTH * 0.75)
      rv, buf = ImGui.InputText(ctx, 'from end##backoffset', tostring(ppInfo.back.offset),
        ImGui.InputTextFlags_CallbackCharFilter, numbersOnlyCallback)
      if ImGui.IsItemDeactivated(ctx) then deactivated = true end
      if kbdEntryIsCompleted(rv) then
        ppInfo.back.offset = tonumber(buf)
        if not ppInfo.back.offset then ppInfo.back.offset = 0 end
        changed = true
      end

      if changed then
        ppInfo.flags = ppFlags
        tx.setFindPostProcessingInfo(ppInfo)
        doUpdate()
      end

      if not ImGui.IsAnyItemActive(ctx) and not deactivated then
        if completionKeyPress() then
          ImGui.CloseCurrentPopup(ctx)
        end
      end

      ImGui.EndPopup(ctx)
    end

    generateLabelOnLine('Post-Processing', true)
  end

  local function generatePresetMenu(source, path, lab, filter, onlyFolders)
    local mousePos = {}
    mousePos.x, mousePos.y = ImGui.GetMousePos(ctx)
    local windowRect = {}
    windowRect.left, windowRect.top = ImGui.GetWindowPos(ctx)
    windowRect.right, windowRect.bottom = ImGui.GetWindowSize(ctx)
    windowRect.right = windowRect.right + windowRect.left
    windowRect.bottom = windowRect.bottom + windowRect.top

    for i = 1, #source do
      local selectText = source[i].label
      if PresetMatches(source[i], filter, onlyFolders) then
        local saveX = ImGui.GetCursorPosX(ctx)
        ImGui.BeginGroup(ctx)

        local rv, selected

        -- ImGui.SelectableFlags_SpanAllColumns works around a bug in DearImGui (https://github.com/ocornut/imgui/issues/8203)
        if source[i].sub then
          if ImGui.BeginMenu(ctx, selectText) then
            generatePresetMenu(source[i].sub, path .. '/' .. selectText, selectText, filter, onlyFolders)
            ImGui.EndMenu(ctx)
          end
        else
          rv, selected = ImGui.Selectable(ctx, selectText, false, ImGui.SelectableFlags_SpanAllColumns)
        end

        ImGui.SameLine(ctx)
        ImGui.SetCursorPosX(ctx, saveX) -- ugly, but the selectable needs info from the checkbox

        local _, itemTop = ImGui.GetItemRectMin(ctx)
        local _, itemBottom = ImGui.GetItemRectMax(ctx)
        local inVert = mousePos.y >= itemTop + framePaddingY and mousePos.y <= itemBottom - framePaddingY and mousePos.x >= windowRect.left and mousePos.x <= windowRect.right
        local srv = ImGui.Selectable(ctx, '##popup' .. (lab and lab or '') .. i .. 'Selectable', inVert, ImGui.SelectableFlags_AllowOverlap | ImGui.SelectableFlags_SpanAllColumns)
        ImGui.EndGroup(ctx)

        if rv or srv then
          if selected or srv then
            -- check if .quantPreset exists first
            local quantFilepath = path .. '/' .. source[i].label .. quantPresetExt
            local qf = io.open(quantFilepath, 'r')
            if qf then
              qf:close()
              -- import .quantPreset
              local params, err = importQuantizePreset(quantFilepath)
              if params then
                tx.clearFindRows()
                tx.clearActionRows()
                selectedFindRow = 0
                selectedActionRow = 0

                -- find Quantize target index
                local quantizeTargetIdx = nil
                for k, v in ipairs(tx.actionTargetEntries) do
                  if v.notation == '$quantize' then
                    quantizeTargetIdx = k
                    break
                  end
                end

                if quantizeTargetIdx then
                  local row = tx.ActionRow()
                  row.targetEntry = quantizeTargetIdx
                  row.quantizeParams = params
                  table.insert(tx.actionRowTable(), row)
                  selectedActionRow = 1
                  lastSelectedRowType = 1

                  presetLabel = source[i].label
                  presetIsEdited = false
                  statusMsg = 'Imported: ' .. source[i].label
                  statusTime = r.time_precise()
                  statusContext = 2
                  doActionUpdate()
                end
              else
                statusMsg = 'Error: ' .. (err or 'unknown')
                statusTime = r.time_precise()
                statusContext = 2
              end
            else
              -- load .tfmrPreset
              local filename = source[i].label .. presetExt
              local success, notes, ignoreSelectInArrange = tx.loadPreset(path .. '/' .. filename)
              if success then
                presetLabel = source[i].label
                endPresetLoad(presetLabel, notes, ignoreSelectInArrange)
                presetIsEdited = false
              end
            end
          end
          ImGui.CloseCurrentPopup(ctx)
        end
      end
    end
    if onlyFolders then
      ImGui.PushStyleColor(ctx, ImGui.Col_Text, 0xCCCCFFCC)
      local rv, selected = ImGui.Selectable(ctx, 'Save presets here...', false)
      if rv and selected then
        presetSubPath = path ~= presetPath and path or nil
        doFindUpdate()
      end

      rv, selected = ImGui.Selectable(ctx, 'New folder here...', false)
      if rv and selected then
        inNewFolderDialog = true
        newFolderParentPath = path
      end

      ImGui.PopStyleColor(ctx)
    end
  end

  local function enumerateTransformerPresets(pPath, onlyFolders)
    local idx = 0
    local fnames = {}
    local fname

    r.EnumerateSubdirectories(pPath, -1)
    fname = r.EnumerateSubdirectories(pPath, idx)
    while fname do
      local entry = { label = fname }
      table.insert(fnames, entry)
      idx = idx + 1
      fname = r.EnumerateSubdirectories(pPath, idx)
    end

    for _, v in ipairs(fnames) do
      local newPath = pPath .. '/' .. v.label
      v.sub = enumerateTransformerPresets(newPath, onlyFolders)
    end

    if not onlyFolders then
      idx = 0
      r.EnumerateFiles(pPath, -1)
      fname = r.EnumerateFiles(pPath, idx)
      while fname do
        if fname:match('%' .. presetExt .. '$') then
          local entry = { label = fname:gsub('%' .. presetExt .. '$', '') }
          table.insert(fnames, entry)
        elseif fname:match('%' .. quantPresetExt .. '$') then
          local entry = { label = fname:gsub('%' .. quantPresetExt .. '$', '') }
          table.insert(fnames, entry)
        end
        idx = idx + 1
        fname = r.EnumerateFiles(pPath, idx)
      end
    end

    local sorted = {}
    for _, v in tg.spairs(fnames, function (t, a, b) return string.lower(t[a].label) < string.lower(t[b].label) end) do
      table.insert(sorted, v)
    end
    return sorted
  end

  local mainValueLabel
  local subtypeValueLabel

  local function decorateTargetLabel(label)
    if label == 'Value 1' then
      label = label .. (tg.isValidString(subtypeValueLabel) and ' (' .. subtypeValueLabel .. ')' or '')
    elseif label == 'Value 2' then
      label = label .. (tg.isValidString(mainValueLabel) and ' (' .. mainValueLabel .. ')' or '')
    end
    return label
  end

  local dontCloseXPos

  local function createPopup(row, name, source, selEntry, fun, special, dontClose)
    if ImGui.BeginPopup(ctx, name, ImGui.WindowFlags_NoMove) then
      if ImGui.IsKeyPressed(ctx, ImGui.Key_Escape) then
        if ImGui.IsPopupOpen(ctx, name, ImGui.PopupFlags_AnyPopupId + ImGui.PopupFlags_AnyPopupLevel) then
          ImGui.CloseCurrentPopup(ctx)
          handledEscape = true
        end
      end

      ImGui.PushStyleColor(ctx, ImGui.Col_HeaderHovered, hoverAlphaCol)
      ImGui.PushStyleColor(ctx, ImGui.Col_HeaderActive, activeAlphaCol)
      local numStyleCol = 2

      local windowRect = {}
      windowRect.left, windowRect.top = ImGui.GetWindowPos(ctx)
      windowRect.right, windowRect.bottom = ImGui.GetWindowSize(ctx)
      windowRect.right = windowRect.right + windowRect.left
      windowRect.bottom = windowRect.bottom + windowRect.top

      local listed = false
      if dontClose then
        if type(dontClose) == 'string' then
          ImGui.Text(ctx, dontClose)
          ImGui.SameLine(ctx)
          dontCloseXPos = ImGui.GetCursorPosX(ctx)
        end
        listed = ImGui.BeginListBox(ctx, '##wrapperBox', nil, currentFrameHeightEx * #source)
      end

      for i = 1, #source do
        local selectText = source[i].label
        local disabled = source[i].disable

        if disabled then ImGui.BeginDisabled(ctx) end

        if source.targetTable then
          selectText = decorateTargetLabel(selectText)
        end
        if not selEntry then selEntry = 1 end
        local selectable = selEntry == -1
        local rv
        if selectable then
          rv = ImGui.Selectable(ctx, selectText, selEntry == i and true or false)
        else
          rv = ImGui.MenuItem(ctx, selectText, nil, selEntry == i)
        end

        if disabled then ImGui.EndDisabled(ctx) end

        ImGui.Spacing(ctx)

        if rv then
          fun(i)
          if not dontClose or selEntry == i then
            ImGui.CloseCurrentPopup(ctx)
          end
        end
      end

      if listed then
        ImGui.EndListBox(ctx)
      end

      ImGui.PopStyleColor(ctx, numStyleCol)

      if special then special(fun, row, source, selEntry) end
      ImGui.EndPopup(ctx)
    end
  end

  ---------------------------------------------------------------------------
  ------------------------------- PRESET RECALL -----------------------------

  local function Spacing(half)
    local posy = ImGui.GetCursorPosY(ctx)
    ImGui.SetCursorPosY(ctx, posy + (currentFrameHeight / (half and 4 or 2)))
  end

  Spacing(true)
  ImGui.AlignTextToFramePadding(ctx)
  ImGui.Button(ctx, 'Recall Preset...', DEFAULT_ITEM_WIDTH * 2)
  if ImGui.IsItemHovered(ctx) and ImGui.IsMouseClicked(ctx, 0) then
    if not tg.dirExists(presetPath) then r.RecursiveCreateDirectory(presetPath, 0) end
    presetTable = enumerateTransformerPresets(presetPath)
    ImGui.OpenPopup(ctx, 'openPresetMenu') -- defined far below
  end

  ImGui.SameLine(ctx)
  ImGui.TextColored(ctx, 0x00AAFFFF, presetLabel .. (presetIsEdited and '*' or ''))

  ---------------------------------------------------------------------------
  ----------------------------------- GEAR ----------------------------------

  MakeGearPopup()
  MakeUndoRedo()
  MakeClearAll()
  MakeFocusME()

  ---------------------------------------------------------------------------
  --------------------------------- FIND ROWS -------------------------------

  ImGui.PushStyleColor(ctx, ImGui.Col_Button, 0x006655FF)
  ImGui.PushStyleColor(ctx, ImGui.Col_ButtonActive, 0x008877FF)
  ImGui.PushStyleColor(ctx, ImGui.Col_ButtonHovered, 0x007766FF)
  ImGui.PushStyleColor(ctx, ImGui.Col_FrameBg, 0x006655FF)

  Spacing()
  ImGui.AlignTextToFramePadding(ctx)

  local optDown = false
  if ImGui.GetKeyMods(ctx) == ImGui.Mod_Alt then
    optDown = true
  end

  ImGui.Button(ctx, 'Insert Criteria', DEFAULT_ITEM_WIDTH * 2)
  if ImGui.IsItemHovered(ctx) and ImGui.IsMouseClicked(ctx, 0) then
    addFindRow()
  end

  ImGui.SameLine(ctx)
  local findButDisabled = (optDown and #tx.findRowTable() == 0) or (not optDown and selectedFindRow == 0)
  if findButDisabled then
    ImGui.BeginDisabled(ctx)
  end
  ImGui.Button(ctx, optDown and 'Clear All Criteria' or 'Remove Criteria', DEFAULT_ITEM_WIDTH * 2)
  if findButDisabled then
    ImGui.EndDisabled(ctx)
  end

  if ImGui.IsItemHovered(ctx) and ImGui.IsMouseClicked(ctx, 0) then
    if optDown then
      tx.clearFindRows()
      selectedFindRow = 0
      doFindUpdate()
    else
      removeFindRow()
    end
  end

  local function rewriteNoteName(buf)
    if buf:match('[A-Ga-g][%-#b]*%d') then
      return tostring(mu.MIDI_NoteNameToNoteNumber(buf))
    end
    return buf
  end

  local function chanMsgToName(chanmsg)
    return chanmsg == 0x00 and 'Any'
      or chanmsg == 0x90 and 'Note'
      or chanmsg == 0xA0 and 'Poly Pressure'
      or chanmsg == 0xB0 and 'Controller'
      or chanmsg == 0xC0 and 'Program Change'
      or chanmsg == 0xD0 and 'Aftertouch'
      or chanmsg == 0xE0 and 'Pitch Bend'
      or chanmsg == 0xF0 and 'System Exclusive'
      or chanmsg == 0x100 and 'Text'
      or 'Unknown'
  end

  local function doHandleTableParam(row, target, condOp, paramType, editorType, index, flags, procFn)
    local isNote = tx.isANote(target, condOp, paramType, index)
    local floatFlags = ImGui.InputTextFlags_CharsDecimal + ImGui.InputTextFlags_CharsNoBlank

    -- TODO: cleanup these attributes & combinations
    local range, bipolar = tx.getRowParamRange(row, target, condOp, paramType, editorType, index)
    if NewHasTable then
      local strVal = row.params[index].textEditorStr
      if not (flags.isMetricOrMusical or flags.isBitField) then
        strVal = tg.ensureNumString(row.params[index].textEditorStr, range, paramType == gdefs.PARAM_TYPE_INTEDITOR)
      end
      strVal = tx.handlePercentString(strVal, row, target, condOp, paramType, editorType, index, range, bipolar)
      row.params[index].textEditorStr = strVal
    end

    if isNote then ImGui.SetNextItemWidth(ctx, DEFAULT_ITEM_WIDTH * 0.75) end
    local editVal = row.params[index].textEditorStr
    if condOp.preEdit then
      editVal = condOp.preEdit(editVal)
    end
    local retval, buf = ImGui.InputText(ctx, '##' .. 'param' .. index .. 'Edit',
      editVal,
      flags.isFloat and floatFlags or ImGui.InputTextFlags_CallbackCharFilter,
      flags.isFloat and nil or isNote and numbersOrNoteNameCallback or flags.isBitField and bitFieldCallback or numbersOnlyCallback)

    if kbdEntryIsCompleted(retval) then
      if isNote then
        buf = rewriteNoteName(buf)
      end
      if condOp.postEdit then
        buf = condOp.postEdit(buf)
      end
      tx.setRowParam(row, index, paramType, editorType, buf, range, condOp.literal and true or false)
      procFn()
      inTextInput = false
      row.dirty = true
    elseif retval then inTextInput = true
    end

    local deactivated = ImGui.IsItemDeactivated(ctx)

    -- note name support
    if isNote then
      if row.dirty or not row.params[index].noteName then
        local noteNum = tonumber(row.params[index].textEditorStr)
        if noteNum then
          row.params[index].noteName = mu.MIDI_NoteNumberToNoteName(noteNum)
        end
      else
        ImGui.SameLine(ctx)
        ImGui.AlignTextToFramePadding(ctx)
        ImGui.TextColored(ctx, 0x7FFFFFCF, '[' .. row.params[index].noteName .. ']')
      end
    else
      row.params[index].noteName = nil
    end

    local rangelabel = condOp.split and condOp.split[index].rangelabel or condOp.rangelabel and condOp.rangelabel[index]
    if rangelabel then
      ImGui.SameLine(ctx)
      ImGui.AlignTextToFramePadding(ctx)
      ImGui.TextColored(ctx, 0xFFFFFF7F, '(' .. rangelabel .. ')')
    elseif range then
      ImGui.SameLine(ctx)
      ImGui.AlignTextToFramePadding(ctx)
      ImGui.PushFont(ctx, fontInfo.small)
      if editorType == gdefs.EDITOR_TYPE_PERCENT
        or condOp.percent or (condOp.split and condOp.split[index].percent) -- hack
      then
        ImGui.TextColored(ctx, 0xFFFFFF7F, '%')
      else
        ImGui.TextColored(ctx, 0xFFFFFF7F, '(' .. (range[1] or '...') .. ' - ' .. (range[2] or '...') .. ')')
      end
      ImGui.PopFont(ctx)
    end

    return deactivated
  end

  local function handleTableParam(row, condOp, paramTab, paramType, index, procFn)
    local rv = false

    if paramType == gdefs.PARAM_TYPE_HIDDEN then return end

    local editorType = row.params[index].editorType
    local flags = {}
    flags.isMetricOrMusical = paramType == gdefs.PARAM_TYPE_METRICGRID or paramType == gdefs.PARAM_TYPE_MUSICAL
    flags.isEveryN = paramType == gdefs.PARAM_TYPE_EVERYN and row.evn
    flags.isBitField = editorType == gdefs.EDITOR_TYPE_BITFIELD
    flags.isFloat = (paramType == gdefs.PARAM_TYPE_FLOATEDITOR or editorType == gdefs.EDITOR_TYPE_PERCENT) and true or false
    flags.isNewMIDIEvent = paramType == gdefs.PARAM_TYPE_NEWMIDIEVENT
    flags.isParam3 = condOp.param3 and paramType ~= gdefs.PARAM_TYPE_MENU -- param3 exception -- make this nicer
    flags.isEventSelector = paramType == gdefs.PARAM_TYPE_EVENTSELECTOR
    flags.isQuantize = paramType == gdefs.PARAM_TYPE_QUANTIZE

    if flags.isParam3 and condOp.param3.tableParamType and condOp.param3.tableParamType[index] then
      paramType = condOp.param3.tableParamType[index]
      if paramType ~= gdefs.PARAM_TYPE_MENU then
        flags.isParam3 = false
      end
    end

    if (flags.isMetricOrMusical and index == 1) -- special case, sorry
      or (flags.isEveryN and index == 1)
      or flags.isNewMIDIEvent
      or flags.isParam3
      or flags.isEventSelector
      or flags.isQuantize
    then
      paramType = gdefs.PARAM_TYPE_MENU
    end

    if condOp.terms >= index then
      local targetTab = row:is_a(tx.FindRow) and tx.findTargetEntries or tx.actionTargetEntries
      local target = targetTab[row.targetEntry]

      if paramType == gdefs.PARAM_TYPE_MENU then
        local canOpen = (flags.isEveryN or flags.isParam3 or flags.isEventSelector or flags.isNewMIDIEvent) and true or #paramTab ~= 0
        local paramEntry = paramTab[row.params[index].menuEntry]
        local label =  #paramTab ~= 0 and paramEntry.label or '---'
        if flags.isEveryN then
          label = (row.evn.isBitField and '(b) ' or '') .. row.evn.textEditorStr .. (row.evn.offset ~= 0 and (' [' .. row.evn.offset .. ']') or '')
        elseif flags.isNewMIDIEvent then
          local isRel = row.nme.relmode and row.params[2].menuEntry ~= tx.NEWEVENT_POSITION_ATPOSITION
          local isRelNeg = isRel and row.nme.posText:sub(1,1) == '-'
          local posText = isRelNeg and row.nme.posText:sub(2) or row.nme.posText
          if index == 2 and (row.params[2].menuEntry == tx.NEWEVENT_POSITION_ATPOSITION or row.nme.relmode) then
             label = label .. (isRelNeg and ' - ' or isRel and ' + ' or ': ') .. posText
          elseif index == 1 then
            label = label .. ': ' .. row.nme.msg2 ..
              ((row.nme.chanmsg >= 0xC0 and row.nme.chanmsg < 0xE0)
                and ''
                or ('/' .. row.nme.msg3)) ..
              (row.nme.chanmsg ~= 0x90
                and ''
                or (' [' .. row.nme.durText .. ']'))
          end
        elseif flags.isParam3 and row.params[3] and row.params[3].menuLabel then
          label = row.params[3].menuLabel(row, target, condOp, NewHasTable)
        elseif flags.isEventSelector then
          label = chanMsgToName(row.evsel.chanmsg) .. ' [' .. (row.evsel.channel == -1 and 'Any' or tostring(row.evsel.channel + 1)) .. ']'
          local useVal1 = row.evsel.chanmsg ~= 0x00 and row.evsel.chanmsg < 0xD0 and row.evsel.useval1
          if useVal1 then
            label = label .. ' ('
            .. (row.evsel.chanmsg == 0x90 and mu.MIDI_NoteNumberToNoteName(row.evsel.msg2) or tostring(row.evsel.msg2))
            .. ')'
          end
        elseif flags.isQuantize then
          label = 'Quantize'
        end
        if flags.isMetricOrMusical and paramEntry.notation ~= '$grid' then
          local mgMods, mgReaSwing = tx.getMetricGridModifiers(row.mg)
          if mgMods == gdefs.MG_GRID_TRIPLET then label = label .. 'T'
          elseif mgMods == gdefs.MG_GRID_DOTTED then label = label .. '.'
          elseif mgMods == gdefs.MG_GRID_SWING then label = label .. 'sw' .. (mgReaSwing and 'R' or '')
          end
          if row.mg.roundmode == 'floor' then label = label .. ' (floor)'
          elseif row.mg.roundmode == 'ceil' then label = label .. ' (ceil)'
          end
        end
        ImGui.Button(ctx, label)
        if canOpen and ImGui.IsItemHovered(ctx) and ImGui.IsMouseClicked(ctx, 0) then
          rv = true
          ImGui.OpenPopup(ctx, 'param' .. index .. 'Menu')
        end
      elseif paramType == gdefs.PARAM_TYPE_INTEDITOR
        or flags.isFloat
        or flags.isMetricOrMusical or flags.isBitField
        or editorType == gdefs.EDITOR_TYPE_PITCHBEND
        or editorType == gdefs.EDITOR_TYPE_PERCENT
      then
        ImGui.BeginGroup(ctx)

        doHandleTableParam(row, target, condOp, paramType, editorType, index, flags, procFn)

        ImGui.EndGroup(ctx)
        if ImGui.IsItemHovered(ctx) then
          if ImGui.IsMouseClicked(ctx, 0) then
            rv = true
          end
        end
      elseif paramType == gdefs.PARAM_TYPE_TIME or paramType == gdefs.PARAM_TYPE_TIMEDUR then
        -- delegate to type's renderUI
        local typeName = paramType == gdefs.PARAM_TYPE_TIME and 'time' or 'timedur'
        local typeDef = tx.TypeRegistry.getType(typeName)
        if typeDef and typeDef.renderUI then
          ImGui.BeginGroup(ctx)
          local widgets = typeDef.renderUI(ctx, ImGui, row, index, {
            onChange = procFn,
            textFlags = ImGui.InputTextFlags_CallbackCharFilter,
            timeFormatCallback = timeFormatOnlyCallback,
          })
          if widgets then
            for _, widget in ipairs(widgets) do
              if widget.widget == 'text' then
                local retval, buf = ImGui.InputText(ctx, '##' .. 'param' .. index .. 'Edit', widget.value, widget.flags or 0, widget.callback)
                if kbdEntryIsCompleted(retval) then
                  if widget.onChange then widget.onChange(buf) end
                  inTextInput = false
                elseif retval then inTextInput = true
                end
              end
            end
          end
          -- rangelabel handling preserved
          local rangelabel = condOp.split and condOp.split[index].rangelabel or condOp.rangelabel and condOp.rangelabel[index]
          if rangelabel then
            ImGui.SameLine(ctx)
            ImGui.AlignTextToFramePadding(ctx)
            ImGui.PushFont(ctx, fontInfo.small)
            ImGui.TextColored(ctx, 0xFFFFFF7F, '(' .. condOp.rangelabel[index] .. ')')
            ImGui.PopFont(ctx)
          end
          ImGui.EndGroup(ctx)
          if ImGui.IsItemHovered(ctx) then
            if ImGui.IsMouseClicked(ctx, 0) then
              rv = true
            end
          end
        end
      end
    end
    return rv
  end

  if showConsoles then
    ImGui.SameLine(ctx)
    ImGui.SetNextItemWidth(ctx, DEFAULT_ITEM_WIDTH * 6)
    local fcrv, fcbuf = ImGui.InputText(ctx, '##findConsole', findConsoleText)
    if kbdEntryIsCompleted(fcrv) then
      findConsoleText = fcbuf
      tx.processFindMacro(findConsoleText)
      inTextInput = false
    elseif fcrv then inTextInput = true
    end

    generateLabelOnLine('Selection Criteria Console')
  end

  Spacing(true)
  ImGui.Separator(ctx)

  ImGui.SetCursorPosY(ctx, ImGui.GetCursorPosY(ctx) + currentFrameHeight)

  ---------------------------------------------------------------------------
  ------------------------------ INTERFACE GEN ------------------------------

  local function handleValueLabels()
    local hasTable, fresh = tx.getHasTable()
    local numTypes = 0
    local foundType
    for k, v in pairs(hasTable) do
      if v == true then
        numTypes = numTypes + 1
        foundType = numTypes > 1 and nil or tonumber(k)
      end
    end

    if numTypes == 0 then
      subtypeValueLabel = 'Databyte 1'
      mainValueLabel = 'Databyte 2'
    elseif numTypes == 1 then
      subtypeValueLabel = tx.getSubtypeValueLabel((foundType >> 4) - 8)
      mainValueLabel = tx.getMainValueLabel((foundType >> 4) - 8)
    else
      subtypeValueLabel = 'Multiple (Databyte 1)'
      mainValueLabel = 'Multiple (Databyte 2)'
    end
    if fresh then NewHasTable = true end
  end

  ---------------------------------------------------------------------------
  -------------------------- TYPE-DELEGATED SPECIAL FNS ---------------------

  -- build options object for type popup functions
  local function buildTypeOptions(onChange)
    return {
      onChange = onChange or function() end,
      styleColors = {
        hoverAlpha = hoverAlphaCol,
        activeAlpha = activeAlphaCol,
      },
      defaultWidth = DEFAULT_ITEM_WIDTH,
      scaled = scaled,
      currentFontWidth = currentFontWidth,
      currentFrameHeight = currentFrameHeight,
      completionKeyPress = completionKeyPress,
      kbdEntryIsCompleted = kbdEntryIsCompleted,
      fontInfo = fontInfo,
      inputFlag = inputFlag,
      bitFieldCallback = bitFieldCallback,
      numbersOnlyCallback = numbersOnlyCallback,
      timeFormatRebuf = tx.timeFormatRebuf,
      lengthFormatRebuf = tx.lengthFormatRebuf,
      noteNumberToNoteName = mu.MIDI_NoteNumberToNoteName,
      dontCloseXPos = dontCloseXPos,
    }
  end

  -- wrapper: metricgrid/musical param1 special (unified)
  local function metricGridParam1SpecialViaType(fun, row, source, entry, isMetric, addSlop)
    local paramEntry = source[entry]
    local callback = isMetric and doActionUpdate or (addSlop and doFindUpdate or doActionUpdate)
    local options = buildTypeOptions(callback)
    options.isMetric = isMetric or false
    options.addSlop = addSlop or false
    mgdefs.renderMetricGridPopup(ctx, ImGui, row, options, paramEntry)
  end

  -- wrapper: everyn param1 special (delegates to evndefs.renderEveryNPopup)
  local function everyNParam1SpecialViaType(fun, row)
    local options = buildTypeOptions(doFindUpdate)
    evndefs.renderEveryNPopup(ctx, ImGui, row, options)
  end

  -- wrapper: newmidievent param1 special (delegates to nmedefs.renderNewMIDIEventParam1Popup)
  local function newMIDIEventParam1SpecialViaType(fun, row)
    local options = buildTypeOptions(doActionUpdate)
    nmedefs.renderNewMIDIEventParam1Popup(ctx, ImGui, row, options)
  end

  -- wrapper: newmidievent param2 special (delegates to nmedefs.renderNewMIDIEventParam2Popup)
  local function newMIDIEventParam2SpecialViaType(fun, row)
    local options = buildTypeOptions(doActionUpdate)
    nmedefs.renderNewMIDIEventParam2Popup(ctx, ImGui, row, options)
  end

  -- wrapper: eventselector param1 special (delegates to evseldefs.renderEventSelectorParam1Popup)
  local function eventSelectorParam1SpecialViaType(fun, row)
    local options = buildTypeOptions(doFindUpdate)
    evseldefs.renderEventSelectorParam1Popup(ctx, ImGui, row, options)
  end

  -- wrapper: eventselector param2 special (delegates to evseldefs.renderEventSelectorParam2Popup)
  local function eventSelectorParam2SpecialViaType(fun, row)
    local options = buildTypeOptions(doFindUpdate)
    evseldefs.renderEventSelectorParam2Popup(ctx, ImGui, row, options)
  end

  ---------------------------------------------------------------------------
  ---------------------- OTHER SPECIAL FNS (NON-MIGRATED) -------------------

  local function musicalSlopParamSpecial(fun, row, underEditCursor)
    local deactivated = false
    ImGui.PushStyleColor(ctx, ImGui.Col_HeaderHovered, hoverAlphaCol)
    ImGui.PushStyleColor(ctx, ImGui.Col_HeaderActive, activeAlphaCol)

    ImGui.Separator(ctx)

    ImGui.AlignTextToFramePadding(ctx)

    ImGui.Text(ctx, '+- % of unit')
    ImGui.SameLine(ctx)

    ImGui.SetNextItemWidth(ctx, DEFAULT_ITEM_WIDTH * 0.75)
    local retval, buf = ImGui.InputText(ctx, '##eventSelectorParam2',
      underEditCursor and row.params[2].textEditorStr or row.evsel.scaleStr,
      ImGui.InputTextFlags_CharsDecimal + ImGui.InputTextFlags_CharsNoBlank)
    local scale = tonumber(buf)
    scale = scale == nil and 100 or scale < 0 and 0 or scale > 100 and 100 or scale
    if underEditCursor then
      row.params[2].textEditorStr = tostring(scale)
    else
      row.evsel.scaleStr = tostring(scale)
    end
    if kbdEntryIsCompleted(retval) then
      inTextInput = false
    elseif retval then inTextInput = true
    end
    if ImGui.IsItemDeactivated(ctx) then deactivated = true end

    if not ImGui.IsAnyItemActive(ctx) and not deactivated then
      if completionKeyPress() then
        ImGui.CloseCurrentPopup(ctx)
      end
    end

    ImGui.PopStyleColor(ctx, 2)
  end

  local function underEditCursorParam1Special(fun, row)
    musicalSlopParamSpecial(fun, row, true)
  end

  local function positionScaleOffsetParam1Special(fun, row)
    local deactivated = false

    ImGui.PushStyleColor(ctx, ImGui.Col_HeaderHovered, hoverAlphaCol)
    ImGui.PushStyleColor(ctx, ImGui.Col_HeaderActive, activeAlphaCol)

    ImGui.AlignTextToFramePadding(ctx)

    ImGui.SetNextItemWidth(ctx, DEFAULT_ITEM_WIDTH * 0.75)
    local _, buf = ImGui.InputText(ctx, 'Scale', row.params[1].textEditorStr, inputFlag | ImGui.InputTextFlags_CharsDecimal | ImGui.InputTextFlags_CharsNoBlank)
    if ImGui.IsItemDeactivated(ctx) then deactivated = true end
    tx.setRowParam(row, 1, gdefs.PARAM_TYPE_FLOATEDITOR, nil, buf, nil, false)

    ImGui.SetNextItemWidth(ctx, DEFAULT_ITEM_WIDTH * 0.75)
    local rv
    rv, buf = ImGui.InputText(ctx, 'Offset', (row.params[3] and row.params[3].textEditorStr) and row.params[3].textEditorStr or gdefs.DEFAULT_LENGTHFORMAT_STRING, inputFlag | ImGui.InputTextFlags_CallbackCharFilter, timeFormatOnlyCallback)
    if rv then
      row.params[3].textEditorStr = tx.lengthFormatRebuf(buf)
    end
    if ImGui.IsItemDeactivated(ctx) then deactivated = true end

    if not ImGui.IsAnyItemActive(ctx) and not deactivated then
      if completionKeyPress() then
        ImGui.CloseCurrentPopup(ctx)
      end
    end

    ImGui.PopStyleColor(ctx, 2)
  end

  local function lineParam1Special(fun, row)
    local deactivated = false

    ImGui.PushStyleColor(ctx, ImGui.Col_HeaderHovered, hoverAlphaCol)
    ImGui.PushStyleColor(ctx, ImGui.Col_HeaderActive, activeAlphaCol)

    ImGui.AlignTextToFramePadding(ctx)

    local _, _, _, target, operation = tx.actionTabsFromTarget(row)
    local paramTypes = tx.getParamTypesForRow(row, target, operation)
    local flags = {}

    if ImGui.IsWindowAppearing(ctx) then ImGui.SetKeyboardFocusHere(ctx) end
    for i = 1, 3, 2 do
      overrideEditorType(row, target, operation, paramTypes, i)
      local paramType = paramTypes[i]
      local editorType = row.params[i].editorType
      flags.isFloat = (paramType == gdefs.PARAM_TYPE_FLOATEDITOR or editorType == gdefs.EDITOR_TYPE_PERCENT) and true or false
      ImGui.AlignTextToFramePadding(ctx)
      ImGui.Text(ctx, i == 1 and 'Lo:' or 'Hi:')
      ImGui.SameLine(ctx)
      ImGui.SetCursorPosX(ctx, currentFontWidth * 4)
      ImGui.SetNextItemWidth(ctx, DEFAULT_ITEM_WIDTH * 0.75)
      if doHandleTableParam(row, target, operation, paramType, editorType, i, flags, doActionUpdate) then deactivated = true end
    end

    if not ImGui.IsAnyItemActive(ctx) and not deactivated then
      if completionKeyPress() then
        ImGui.CloseCurrentPopup(ctx)
      end
    end

    ImGui.PopStyleColor(ctx, 2)
  end

  local function lineParam2Special(fun, row)
    local deactivated = false

    ImGui.PushStyleColor(ctx, ImGui.Col_HeaderHovered, hoverAlphaCol)
    ImGui.PushStyleColor(ctx, ImGui.Col_HeaderActive, activeAlphaCol)

    ImGui.Separator(ctx)

    ImGui.AlignTextToFramePadding(ctx)

    ImGui.SetNextItemWidth(ctx, DEFAULT_ITEM_WIDTH * 0.75)
    -- TODO disabled
    if row.params[2].menuEntry == 1 then ImGui.BeginDisabled(ctx) end
    -- if not row.params[3].mod then row.params[3].mod = 2 end -- necessary?
    local mod = row.params[3].mod
    local modrange = row.params[3].modrange
    if modrange then
      mod = (modrange[1] and mod < modrange[1]) and modrange[1] or (modrange[2] and mod > modrange[2]) and modrange[2] or mod
    end

    local DBL_MAX = 1.79769e+308
    local dmin = row.params[2].menuEntry == 4 and -1 or 0
    local dmax = row.params[2].menuEntry == 4 and 1 or DBL_MAX
    local _, dmod = ImGui.DragDouble(ctx, 'Curve Var.', mod, 0.005, dmin, dmax, '%0.3f')
    -- local rv, buf = ImGui.InputText(ctx, 'Exp/Log Factor', tostring(mod), inputFlag | ImGui.InputTextFlags_CharsDecimal | ImGui.InputTextFlags_CharsNoBlank)
    if ImGui.IsItemDeactivated(ctx) then deactivated = true end
    if row.params[2].menuEntry == 1 then ImGui.EndDisabled(ctx) end

    mod = dmod
    -- mod = tonumber(buf)
    if mod then
      if modrange then
        mod = (modrange[1] and mod < modrange[1]) and modrange[1] or (modrange[2] and mod > modrange[2]) and modrange[2] or mod
      elseif mod < 0 then
        mod = 0
      end
      row.params[3].mod = mod
    end

    if not ImGui.IsAnyItemActive(ctx) and not deactivated then
      if completionKeyPress() then
        ImGui.CloseCurrentPopup(ctx)
      end
    end

    ImGui.PopStyleColor(ctx, 2)
  end

  -- TODO collapse some of this logic
  -- TODO refactor, is 'fun' even used anywhere?
  local function threshParam2Special(fun, row)
    local deactivated = false

    ImGui.PushStyleColor(ctx, ImGui.Col_HeaderHovered, hoverAlphaCol)
    ImGui.PushStyleColor(ctx, ImGui.Col_HeaderActive, activeAlphaCol)

    ImGui.AlignTextToFramePadding(ctx)

    local _, _, _, target, operation = tx.actionTabsFromTarget(row)
    local paramTypes = tx.getParamTypesForRow(row, target, operation)
    local flags = {}

    if ImGui.IsWindowAppearing(ctx) then ImGui.SetKeyboardFocusHere(ctx) end
    for i = 2, 3 do
      overrideEditorType(row, target, operation, paramTypes, i)
      local paramType = paramTypes[i]
      local editorType = row.params[i].editorType
      flags.isFloat = (paramType == gdefs.PARAM_TYPE_FLOATEDITOR or editorType == gdefs.EDITOR_TYPE_PERCENT) and true or false
      ImGui.AlignTextToFramePadding(ctx)
      ImGui.Text(ctx, i == 2 and 'Lo:' or 'Hi:')
      ImGui.SameLine(ctx)
      ImGui.SetCursorPosX(ctx, currentFontWidth * 4)
      ImGui.SetNextItemWidth(ctx, DEFAULT_ITEM_WIDTH * 0.75)
      if doHandleTableParam(row, target, operation, paramType, editorType, i, flags, doActionUpdate) then deactivated = true end
    end

    if not ImGui.IsAnyItemActive(ctx) and not deactivated then
      if completionKeyPress() then
        ImGui.CloseCurrentPopup(ctx)
      end
    end

    ImGui.PopStyleColor(ctx, 2)
  end

  ----------------------------------------------
  ---------- SELECTION CRITERIA TABLE ----------
  ----------------------------------------------

  local timeFormatColumnName = 'Bar Range/Time Base'

  local findColumns = {
    '(',
    'Target',
    'Not',
    'Condition',
    'Parameter 1',
    'Parameter 2',
    timeFormatColumnName,
    ')',
    'Boolean'
  }

  local tableHeight = currentFrameHeight * 6.2
  local restoreY = ImGui.GetCursorPosY(ctx) + tableHeight
  if ImGui.BeginTable(ctx, 'Selection Criteria', #findColumns - (showTimeFormatColumn == false and 1 or 0), ImGui.TableFlags_ScrollY + ImGui.TableFlags_BordersInnerH, 0, tableHeight) then

    ImGui.PushStyleColor(ctx, ImGui.Col_HeaderHovered, 0x00000000)
    ImGui.PushStyleColor(ctx, ImGui.Col_HeaderActive, 0x00000000)
    for _, label in ipairs(findColumns) do
      if showTimeFormatColumn or label ~= timeFormatColumnName then
        local narrow = (label == '(' or label == ')' or label == 'Not' or label == 'Boolean')
        local flags = narrow and ImGui.TableColumnFlags_WidthFixed or ImGui.TableColumnFlags_WidthStretch
        local colwid = narrow and (label == 'Boolean' and scaled(70) or scaled(PAREN_COLUMN_WIDTH)) or nil
        ImGui.TableSetupColumn(ctx, label, flags, colwid)
      end
    end
    ImGui.TableHeadersRow(ctx)
    ImGui.PopStyleColor(ctx)
    ImGui.PopStyleColor(ctx)

    handleValueLabels()

    for k, v in ipairs(tx.findRowTable()) do
      ImGui.PushID(ctx, tostring(k))
      local currentRow = v
      local currentFindTarget, currentFindCondition

      currentRow.dirty = false
      if v.disabled then ImGui.BeginDisabled(ctx) end

      local conditionEntries, param1Entries, param2Entries
      conditionEntries, param1Entries, param2Entries, currentFindTarget, currentFindCondition = tx.findTabsFromTarget(currentRow)

      ImGui.TableNextRow(ctx)

      if k == selectedFindRow then
        ImGui.TableSetBgColor(ctx, ImGui.TableBgTarget_RowBg0, 0x77FFFF1F)
      end

      local colIdx = 0

      ImGui.TableSetColumnIndex(ctx, colIdx) -- '('
      if currentRow.startParenEntry < 2 then
        ImGui.InvisibleButton(ctx, '##startParen', scaled(PAREN_COLUMN_WIDTH), currentFrameHeight) -- or we can't test hover/click properly
      else
        ImGui.Button(ctx, tx.startParenEntries[currentRow.startParenEntry].label)
      end
      if currentRow.targetEntry > 0 and ImGui.IsItemHovered(ctx) and ImGui.IsMouseClicked(ctx, 0) then
        ImGui.OpenPopup(ctx, 'startParenMenu')
        selectedFindRow = k
        lastSelectedRowType = 0 -- Find
      end

      colIdx = colIdx + 1
      ImGui.TableSetColumnIndex(ctx, colIdx) -- 'Target'
      local targetText = currentRow.targetEntry > 0 and currentFindTarget.label or '---'
      ImGui.Button(ctx, decorateTargetLabel(targetText))
      if currentRow.targetEntry > 0 and ImGui.IsItemHovered(ctx) and ImGui.IsMouseClicked(ctx, 0) then
        selectedFindRow = k
        lastSelectedRowType = 0 -- Find
        currentRow.except = true
        doFindUpdate()
        ImGui.OpenPopup(ctx, 'targetMenu')
      end
      if not ImGui.IsPopupOpen(ctx, 'targetMenu') and currentRow.except then
        currentRow.except = nil
        doFindUpdate()
      end

      colIdx = colIdx + 1
      ImGui.TableSetColumnIndex(ctx, colIdx) -- 'Not'
      if not currentFindCondition.notnot then
        ImGui.PushFont(ctx, fontInfo.smaller)
        local yCache = ImGui.GetCursorPosY(ctx)
        local _, smallerHeight = ImGui.CalcTextSize(ctx, '0') -- could make this global if it is expensive
        ImGui.SetCursorPosY(ctx, yCache + ((currentFrameHeight - smallerHeight) / 2))
        local rv, selected = ImGui.Checkbox(ctx, '##notBox', currentRow.isNot)
        if rv then
          currentRow.isNot = selected
        end
        ImGui.SetCursorPosY(ctx, yCache)
        ImGui.PopFont(ctx)
      end

      colIdx = colIdx + 1
      ImGui.TableSetColumnIndex(ctx, colIdx) -- 'Condition'
      ImGui.Button(ctx, #conditionEntries ~= 0 and currentFindCondition.label or '---')
      if #conditionEntries ~= 0 and ImGui.IsItemHovered(ctx) and ImGui.IsMouseClicked(ctx, 0) then
        selectedFindRow = k
        lastSelectedRowType = 0 -- Find
        ImGui.OpenPopup(ctx, 'conditionMenu')
      end

      local paramTypes = tx.getParamTypesForRow(currentRow, currentFindTarget, currentFindCondition)

      colIdx = colIdx + 1
      ImGui.TableSetColumnIndex(ctx, colIdx) -- 'Parameter 1'
      overrideEditorType(currentRow, currentFindTarget, currentFindCondition, paramTypes, 1)
      if handleTableParam(currentRow, currentFindCondition, param1Entries, paramTypes[1], 1, doFindUpdate) then
        selectedFindRow = k
        lastSelectedRowType = 0
      end

      colIdx = colIdx + 1
      ImGui.TableSetColumnIndex(ctx, colIdx) -- 'Parameter 2'
      overrideEditorType(currentRow, currentFindTarget, currentFindCondition, paramTypes, 2)
      if handleTableParam(currentRow, currentFindCondition, param2Entries, paramTypes[2], 2, doFindUpdate) then
        selectedFindRow = k
        lastSelectedRowType = 0
      end

      -- unused currently
      if showTimeFormatColumn then
        colIdx = colIdx + 1
        ImGui.TableSetColumnIndex(ctx, colIdx) -- Time format
        if (paramTypes[1] == gdefs.PARAM_TYPE_TIME or paramTypes[1] == gdefs.PARAM_TYPE_TIMEDUR) and currentFindCondition.terms ~= 0 then
          ImGui.Button(ctx, tx.findTimeFormatEntries[currentRow.timeFormatEntry].label or '---')
          if ImGui.IsItemHovered(ctx) and ImGui.IsMouseClicked(ctx, 0) then
            selectedFindRow = k
            lastSelectedRowType = 0
            ImGui.OpenPopup(ctx, 'timeFormatMenu')
          end
        end
      end

      colIdx = colIdx + 1
      ImGui.TableSetColumnIndex(ctx, colIdx) -- End Paren
      if currentRow.endParenEntry < 2 then
        ImGui.InvisibleButton(ctx, '##endParen', scaled(PAREN_COLUMN_WIDTH), currentFrameHeight) -- or we can't test hover/click properly
      else
        ImGui.Button(ctx, tx.endParenEntries[currentRow.endParenEntry].label)
      end
      if currentRow.targetEntry > 0 and ImGui.IsItemHovered(ctx) and ImGui.IsMouseClicked(ctx, 0) then
        ImGui.OpenPopup(ctx, 'endParenMenu')
        selectedFindRow = k
        lastSelectedRowType = 0
      end

      colIdx = colIdx + 1
      ImGui.TableSetColumnIndex(ctx, colIdx) -- Boolean
      if k ~= #tx.findRowTable() then
        ImGui.Button(ctx, tx.findBooleanEntries[currentRow.booleanEntry].label or '---', 50)
        if ImGui.IsItemHovered(ctx) and ImGui.IsMouseClicked(ctx, 0) then
          currentRow.booleanEntry = currentRow.booleanEntry == 1 and 2 or 1
          selectedFindRow = k
          lastSelectedRowType = 0
          doFindUpdate()
        end
      end

      if v.disabled then ImGui.EndDisabled(ctx) end

      ImGui.SameLine(ctx)

      ImGui.PushStyleColor(ctx, ImGui.Col_HeaderHovered, 0x00000000)
      ImGui.PushStyleColor(ctx, ImGui.Col_HeaderActive, 0x00000000)
      if ImGui.Selectable(ctx, '##rowGroup', false, ImGui.SelectableFlags_SpanAllColumns | ImGui.SelectableFlags_AllowOverlap) then
        selectedFindRow = k
        lastSelectedRowType = 0
      end
      ImGui.PopStyleColor(ctx)
      ImGui.PopStyleColor(ctx)

      if ImGui.IsItemHovered(ctx) and ImGui.GetKeyMods(ctx) == ImGui.Mod_None and ImGui.IsMouseClicked(ctx, ImGui.MouseButton_Right) then
        selectedFindRow = k
        lastSelectedRowType = 0
        ImGui.OpenPopup(ctx, 'defaultFindRow')
      end

      if ImGui.BeginPopup(ctx, 'defaultFindRow', ImGui.WindowFlags_NoMove) then
        if ImGui.IsKeyPressed(ctx, ImGui.Key_Escape) then
          if ImGui.IsPopupOpen(ctx, 'defaultFindRow', ImGui.PopupFlags_AnyPopupId + ImGui.PopupFlags_AnyPopupLevel) then
            ImGui.CloseCurrentPopup(ctx)
            handledEscape = true
          end
        end
        ImGui.Separator(ctx)
        if ImGui.Selectable(ctx, 'Make This Row Default For New Criteria', false) then
          defaultFindRow = tx.findRowToNotation(tx.findRowTable()[selectedFindRow])
          r.SetExtState(scriptID, 'defaultFindRow', defaultFindRow, true)
          ImGui.CloseCurrentPopup(ctx)
        end
        ImGui.Spacing(ctx)
        ImGui.Separator(ctx)
        ImGui.Spacing(ctx)
        if ImGui.Selectable(ctx, 'Clear Row Default', false) then
          r.DeleteExtState(scriptID, 'defaultFindRow', true)
          defaultFindRow = nil
          ImGui.CloseCurrentPopup(ctx)
        end
        ImGui.EndPopup(ctx)
      end

      createPopup(currentRow, 'startParenMenu', tx.startParenEntries, currentRow.startParenEntry, function(i)
          currentRow.startParenEntry = i
          doFindUpdate()
        end)

      createPopup(currentRow, 'endParenMenu', tx.endParenEntries, currentRow.endParenEntry, function(i)
          currentRow.endParenEntry = i
          doFindUpdate()
        end)

      createPopup(currentRow, 'targetMenu', tx.findTargetEntries, currentRow.targetEntry, function(i)
          local oldNotation = currentFindCondition.notation
          currentRow:init()
          currentRow.targetEntry = i
          conditionEntries = tx.findTabsFromTarget(currentRow)
          for kk, vv in ipairs(conditionEntries) do
            if vv.notation == oldNotation then currentRow.conditionEntry = kk break end
          end
          setupRowFormat(currentRow, conditionEntries)
          doFindUpdate()
        end)

      createPopup(currentRow, 'conditionMenu', conditionEntries, currentRow.conditionEntry, function(i)
          currentRow.conditionEntry = i
          setupRowFormat(currentRow, conditionEntries)
          doFindUpdate()
        end)

      createPopup(currentRow, 'param1Menu', param1Entries, currentRow.params[1].menuEntry, function(i, isSpecial)
          if not isSpecial then
            if paramTypes[1] == gdefs.PARAM_TYPE_EVENTSELECTOR then
              currentRow.evsel.chanmsg = tonumber(param1Entries[i].text)
            end
            currentRow.params[1].menuEntry = i
          end
          doFindUpdate()
        end,
        (paramTypes[1] == gdefs.PARAM_TYPE_METRICGRID or paramTypes[1] == gdefs.PARAM_TYPE_MUSICAL)
            and function(fun, row, source, entry)
              metricGridParam1SpecialViaType(fun, row, source, entry, true, true)
            end
          or paramTypes[1] == gdefs.PARAM_TYPE_EVERYN
            and everyNParam1SpecialViaType
          or paramTypes[1] == gdefs.PARAM_TYPE_EVENTSELECTOR
            and eventSelectorParam1SpecialViaType
          or conditionEntries[currentRow.conditionEntry].notation == ':undereditcursor'
            and underEditCursorParam1Special
          or nil,
        paramTypes[1] == gdefs.PARAM_TYPE_EVENTSELECTOR and 'Type' or false)

      createPopup(currentRow, 'param2Menu', param2Entries, currentRow.params[2].menuEntry, function(i)
          currentRow.params[2].menuEntry = i
          doFindUpdate()
        end,
        paramTypes[1] == gdefs.PARAM_TYPE_EVENTSELECTOR
          and eventSelectorParam2SpecialViaType
        or nil)

      if showTimeFormatColumn then
        createPopup(currentRow, 'timeFormatMenu', tx.findTimeFormatEntries, currentRow.timeFormatEntry, function(i)
            currentRow.timeFormatEntry = i
            doFindUpdate()
          end)
      end

      ImGui.PopID(ctx)
    end

    ImGui.EndTable(ctx)
  end

  generateLabelOnLine('Selection Criteria', true)

  ---------------------------------------------------------------------------
  ------------------------------- FIND BUTTONS ------------------------------

  ImGui.SetCursorPosY(ctx, restoreY)

  Spacing(true)
  local saveSeparatorX = ImGui.GetCursorPosX(ctx)

  ImGui.Separator(ctx)

  ImGui.SetCursorPosY(ctx, ImGui.GetCursorPosY(ctx) + currentFrameHeight)

  ImGui.AlignTextToFramePadding(ctx)

  ImGui.Button(ctx, tx.findScopeTable[tx.currentFindScope()].label, DEFAULT_ITEM_WIDTH * 2)
  if ImGui.IsItemHovered(ctx) and ImGui.IsMouseClicked(ctx, 0) then
    ImGui.OpenPopup(ctx, 'findScopeMenu')
  end

  ImGui.SameLine(ctx)

  local saveX, saveY = ImGui.GetCursorPos(ctx)

  generateLabelOnLine('Selection Scope', true)

  createPopup(nil, 'findScopeMenu', tx.findScopeTable, tx.currentFindScope(), function(i)
    tx.setCurrentFindScope(i)
    doUpdate()
  end)

  ImGui.SetCursorPos(ctx, saveX, saveY)

  local findScopeNotation = tx.findScopeTable[tx.currentFindScope()].notation
  local isActiveEditorScope = findScopeNotation == '$midieditor'

  if not isActiveEditorScope then ImGui.BeginDisabled(ctx) end

  ImGui.Button(ctx, tx.getFindScopeFlagLabel(), DEFAULT_ITEM_WIDTH * 1.7)
  if ImGui.IsItemHovered(ctx) and ImGui.IsMouseClicked(ctx, 0) then
    ImGui.OpenPopup(ctx, 'findScopeFlagMenu')
  end

  if ImGui.BeginPopup(ctx, 'findScopeFlagMenu', ImGui.WindowFlags_NoMove) then
    if ImGui.IsKeyPressed(ctx, ImGui.Key_Escape) then
      ImGui.CloseCurrentPopup(ctx)
      handledEscape = true
    end
    local rv, sel = ImGui.Checkbox(ctx, 'Selected Events', tx.getFindScopeFlags() & tx.FIND_SCOPE_FLAG_SELECTED_ONLY ~= 0)
    if rv then
      local oldflags = tx.getFindScopeFlags()
      local newflags = sel and (oldflags | tx.FIND_SCOPE_FLAG_SELECTED_ONLY) or (oldflags & ~tx.FIND_SCOPE_FLAG_SELECTED_ONLY)
      tx.setFindScopeFlags(newflags)
      doUpdate()
    end

    rv, sel = ImGui.Checkbox(ctx, 'Active Note Row (+ notes only)', tx.getFindScopeFlags() & tx.FIND_SCOPE_FLAG_ACTIVE_NOTE_ROW ~= 0)
    if rv then
      local oldflags = tx.getFindScopeFlags()
      local newflags = sel and (oldflags | tx.FIND_SCOPE_FLAG_ACTIVE_NOTE_ROW) or (oldflags & ~tx.FIND_SCOPE_FLAG_ACTIVE_NOTE_ROW)
      tx.setFindScopeFlags(newflags)
      doUpdate()
    end
    ImGui.EndPopup(ctx)
  end

  ImGui.SameLine(ctx)

  saveX, saveY = ImGui.GetCursorPos(ctx)

  generateLabelOnLine('Scope Mods', true)

  if not isActiveEditorScope then ImGui.EndDisabled(ctx) end

  ImGui.SetCursorPos(ctx, saveX, saveY)

  ImGui.Button(ctx, tx.getFindPostProcessingLabel(), DEFAULT_ITEM_WIDTH * 1.7)
  if ImGui.IsItemHovered(ctx) and ImGui.IsMouseClicked(ctx, 0) then
    ImGui.OpenPopup(ctx, 'findPostPocessingMenu')
  end

  generateFindPostProcessingPopup()

  ImGui.SameLine(ctx)

  local crx = ImGui.GetContentRegionMax(ctx)
  -- use cached framePaddingX (perf)

  ImGui.SetCursorPos(ctx, crx - (DEFAULT_ITEM_WIDTH * 1.5), saveY)
  ImGui.SetNextItemWidth(ctx, DEFAULT_ITEM_WIDTH * 1.5)
  local rv, buf = ImGui.InputText(ctx, '##notesInChord', tostring(tg.getNotesInChord()),
                                  inputFlag | ImGui.InputTextFlags_CallbackCharFilter,
                                  numbersOnlyCallback)
  if kbdEntryIsCompleted(rv) then
    tg.setNotesInChord(buf)
    r.SetExtState(scriptID, 'notesInChord', tostring(tg.getNotesInChord()), true)
    ImGui.SetKeyboardFocusHere(ctx)
  end
  generateLabelOnLine('# Notes in Chord', true)

  ImGui.AlignTextToFramePadding(ctx)
  ImGui.Text(ctx, findParserError)
  ImGui.SameLine(ctx)


  ImGui.PopStyleColor(ctx, 4)

  ImGui.SetCursorPosX(ctx, saveSeparatorX)

  Spacing(true)
  ImGui.Separator(ctx)
  ImGui.SameLine(ctx)
  ImGui.SetCursorPos(ctx, saveSeparatorX, ImGui.GetCursorPosY(ctx) + 15)
  ImGui.Separator(ctx)

  ---------------------------------------------------------------------------
  -------------------------------- ACTION ROWS ------------------------------

  ImGui.PushStyleColor(ctx, ImGui.Col_Button, 0x550077FF)
  ImGui.PushStyleColor(ctx, ImGui.Col_ButtonActive, 0x770099FF)
  ImGui.PushStyleColor(ctx, ImGui.Col_ButtonHovered, 0x660088FF)
  ImGui.PushStyleColor(ctx, ImGui.Col_FrameBg, 0x440066FF)

  ImGui.AlignTextToFramePadding(ctx)

  ImGui.SetCursorPosY(ctx, ImGui.GetCursorPosY(ctx) + currentFrameHeight * 0.75)

  ImGui.Button(ctx, 'Insert Action', DEFAULT_ITEM_WIDTH * 2)
  if ImGui.IsItemHovered(ctx) and ImGui.IsMouseClicked(ctx, 0) then
    local numRows = #tx.actionRowTable()
    addActionRow()

    if numRows == 0 then
      local scope = tx.actionScopeTable[tx.currentActionScope()].notation
      if scope:match('select') then -- change to Transform scope if we're in a Select scope
        for k, v in ipairs(tx.actionScopeTable) do
          if v.notation == '$transform' then
            tx.setCurrentActionScope(k)
            doUpdate()
          end
        end
      end
    end
  end

  ImGui.SameLine(ctx)
  local actButDisabled = (optDown and #tx.actionRowTable() == 0) or (not optDown and selectedActionRow == 0)
  if actButDisabled then
    ImGui.BeginDisabled(ctx)
  end
  ImGui.Button(ctx, optDown and 'Clear All Actions' or 'Remove Action', DEFAULT_ITEM_WIDTH * 2)
  if actButDisabled then
    ImGui.EndDisabled(ctx)
  end

  if ImGui.IsItemHovered(ctx) and ImGui.IsMouseClicked(ctx, 0) then
    if optDown then
      tx.clearActionRows()
      selectedActionRow = 0
      doActionUpdate()
    else
      removeActionRow()
    end
  end

  if showConsoles then
    ImGui.SameLine(ctx)
    ImGui.SetNextItemWidth(ctx, DEFAULT_ITEM_WIDTH * 6)
    local acrv, acbuf = ImGui.InputText(ctx, '##actionConsole', actionConsoleText)
    if kbdEntryIsCompleted(acrv) then
      actionConsoleText = acbuf
      tx.processActionMacro(actionConsoleText)
      inTextInput = false
    elseif acrv then inTextInput = true
    end

    generateLabelOnLine('Action Console')
  end

  Spacing(true)
  ImGui.Separator(ctx)

  ImGui.SetCursorPosY(ctx, ImGui.GetCursorPosY(ctx) + currentFrameHeight)

  ----------------------------------------------
  ---------------- ACTIONS TABLE ---------------
  ----------------------------------------------

  local actionColumns = {
    'Target',
    'Operation',
    'Parameter 1',
    'Parameter 2'
  }

  restoreY = ImGui.GetCursorPosY(ctx) + tableHeight

  if ImGui.BeginTable(ctx, 'Actions', #actionColumns, ImGui.TableFlags_ScrollY + ImGui.TableFlags_BordersInnerH, 0, tableHeight) then

    ImGui.PushStyleColor(ctx, ImGui.Col_HeaderHovered, 0x00000000)
    ImGui.PushStyleColor(ctx, ImGui.Col_HeaderActive, 0x00000000)
    for _, label in ipairs(actionColumns) do
      local flags = ImGui.TableColumnFlags_None
      ImGui.TableSetupColumn(ctx, label, flags)
    end
    ImGui.TableHeadersRow(ctx)
    ImGui.PopStyleColor(ctx)
    ImGui.PopStyleColor(ctx)

    for k, v in ipairs(tx.actionRowTable()) do
      ImGui.PushID(ctx, tostring(k))
      local currentRow = v
      local currentActionTarget, currentActionOperation

      currentRow.dirty = false
      if v.disabled then ImGui.BeginDisabled(ctx) end

      local operationEntries, param1Entries, param2Entries
      operationEntries, param1Entries, param2Entries, currentActionTarget, currentActionOperation = tx.actionTabsFromTarget(currentRow)

      ImGui.TableNextRow(ctx)

      if k == selectedActionRow then
        ImGui.TableSetBgColor(ctx, ImGui.TableBgTarget_RowBg0, 0xFF77FF1F)
      end

      ImGui.TableSetColumnIndex(ctx, 0) -- 'Target'
      local targetText = currentRow.targetEntry > 0 and currentActionTarget.label or '---'
      ImGui.Button(ctx, decorateTargetLabel(targetText))
      if currentRow.targetEntry > 0 and ImGui.IsItemHovered(ctx) and ImGui.IsMouseClicked(ctx, 0) then
        selectedActionRow = k
        lastSelectedRowType = 1
        ImGui.OpenPopup(ctx, 'targetMenu')
      end

      ImGui.TableSetColumnIndex(ctx, 1) -- 'Operation'
      ImGui.Button(ctx, #operationEntries ~= 0 and currentActionOperation.label or '---')
      if #operationEntries ~= 0 and ImGui.IsItemHovered(ctx) and ImGui.IsMouseClicked(ctx, 0) then
        selectedActionRow = k
        lastSelectedRowType = 1
        ImGui.OpenPopup(ctx, 'operationMenu')
      end

      local paramTypes = tx.getParamTypesForRow(currentRow, currentActionTarget, currentActionOperation)

      -- Check if type has renderUI (quantize migrated, others pending)
      local _, typeDef = tx.TypeRegistry.detectType(currentActionOperation)
      if typeDef and typeDef.renderUI then
        ImGui.TableSetColumnIndex(ctx, 2)
        local rowIdx = k  -- capture for closure
        local typeOptions = buildTypeOptions(doActionUpdate)
        typeOptions.onOpenChildWindow = function(row, index)
          selectedActionRow = rowIdx
          lastSelectedRowType = 1
          showQuantizeConfig = true
          local params = row.quantizeParams or quantizeUI.defaultParams()
          quantizeWorkingParams = tg.tableCopy(params)
        end
        typeOptions.onOpenPopup = function(popupName, row, renderFn)
          selectedActionRow = rowIdx
          lastSelectedRowType = 1
          ImGui.OpenPopup(ctx, popupName)
        end
        typeOptions.paramTab = param1Entries
        typeOptions.rowIndex = rowIdx

        local widgets = typeDef.renderUI(ctx, ImGui, currentRow, 1, typeOptions)
        renderTypeWidgets(widgets)

        -- Handle NewMIDIEvent popups (param1 and param2)
        if currentActionOperation.newevent then
          local popup1Name = 'newMIDIEvent_param1_' .. rowIdx
          local popup2Name = 'newMIDIEvent_param2_' .. rowIdx
          if ImGui.BeginPopup(ctx, popup1Name, ImGui.WindowFlags_NoMove) then
            if ImGui.IsKeyPressed(ctx, ImGui.Key_Escape) then
              ImGui.CloseCurrentPopup(ctx)
              handledEscape = true
            end
            nmedefs.renderNewMIDIEventParam1Popup(ctx, ImGui, currentRow, typeOptions)
            ImGui.EndPopup(ctx)
          end
          if ImGui.BeginPopup(ctx, popup2Name, ImGui.WindowFlags_NoMove) then
            if ImGui.IsKeyPressed(ctx, ImGui.Key_Escape) then
              ImGui.CloseCurrentPopup(ctx)
              handledEscape = true
            end
            nmedefs.renderNewMIDIEventParam2Popup(ctx, ImGui, currentRow, typeOptions)
            ImGui.EndPopup(ctx)
          end
        end

        ImGui.TableSetColumnIndex(ctx, 3)  -- empty column 3 (button handled by widgets)
      else
        -- Normal parameter rendering
        ImGui.TableSetColumnIndex(ctx, 2) -- 'Parameter 1'
        overrideEditorType(currentRow, currentActionTarget, currentActionOperation, paramTypes, 1)
        if handleTableParam(currentRow, currentActionOperation, param1Entries, paramTypes[1], 1, doActionUpdate) then
          selectedActionRow = k
          lastSelectedRowType = 1
        end

        ImGui.TableSetColumnIndex(ctx, 3) -- 'Parameter 2'
        overrideEditorType(currentRow, currentActionTarget, currentActionOperation, paramTypes, 2)
        if handleTableParam(currentRow, currentActionOperation, param2Entries, paramTypes[2], 2, doActionUpdate) then
          selectedActionRow = k
          lastSelectedRowType = 1
        end
      end

      if currentActionOperation.param3 then
        overrideEditorType(currentRow, currentActionTarget, currentActionOperation, paramTypes, 3)
      end

      if v.disabled then ImGui.EndDisabled(ctx) end

      ImGui.SameLine(ctx)

      ImGui.PushStyleColor(ctx, ImGui.Col_HeaderHovered, 0x00000000)
      ImGui.PushStyleColor(ctx, ImGui.Col_HeaderActive, 0x00000000)
      if ImGui.Selectable(ctx, '##rowGroup', false, ImGui.SelectableFlags_SpanAllColumns | ImGui.SelectableFlags_AllowOverlap) then
        selectedActionRow = k
        lastSelectedRowType = 1
      end
      ImGui.PopStyleColor(ctx)
      ImGui.PopStyleColor(ctx)

      if ImGui.IsItemHovered(ctx) and ImGui.GetKeyMods(ctx) == ImGui.Mod_None and ImGui.IsMouseClicked(ctx, ImGui.MouseButton_Right) then
        selectedActionRow = k
        lastSelectedRowType = 1
        ImGui.OpenPopup(ctx, 'defaultActionRow')
      end

      -- TODO: row drag/drop
      -- if ImGui.BeginDragDropSource(ctx) then
      --   ImGui.SetDragDropPayload(ctx, 'row', 'somedata')
      --   ImGui.EndDragDropSource(ctx)
      -- end

      if ImGui.BeginPopup(ctx, 'defaultActionRow', ImGui.WindowFlags_NoMove) then
        if ImGui.IsKeyPressed(ctx, ImGui.Key_Escape) then
          if ImGui.IsPopupOpen(ctx, 'defaultActionRow', ImGui.PopupFlags_AnyPopupId + ImGui.PopupFlags_AnyPopupLevel) then
            ImGui.CloseCurrentPopup(ctx)
            handledEscape = true
          end
        end
        if ImGui.Selectable(ctx, 'Make This Row Default For New Actions', false) then
          defaultActionRow = tx.actionRowToNotation(tx.actionRowTable()[selectedActionRow])
          r.SetExtState(scriptID, 'defaultActionRow', defaultActionRow, true)
          ImGui.CloseCurrentPopup(ctx)
        end
        ImGui.Spacing(ctx)
        ImGui.Separator(ctx)
        ImGui.Spacing(ctx)
        if ImGui.Selectable(ctx, 'Clear Row Default', false) then
          r.DeleteExtState(scriptID, 'defaultActionRow', true)
          defaultActionRow = nil
          ImGui.CloseCurrentPopup(ctx)
        end
        ImGui.EndPopup(ctx)
      end

      createPopup(currentRow, 'targetMenu', tx.actionTargetEntries, currentRow.targetEntry, function(i)
          local oldNotation = currentActionOperation.notation
          currentRow:init()
          currentRow.targetEntry = i
          operationEntries = tx.actionTabsFromTarget(currentRow)
          for kk, vv in ipairs(operationEntries) do
            if vv.notation == oldNotation then currentRow.operationEntry = kk break end
          end
          setupRowFormat(currentRow, operationEntries)
          doActionUpdate()
        end)

      createPopup(currentRow, 'operationMenu', operationEntries, currentRow.operationEntry, function(i)
          currentRow.operationEntry = i
          setupRowFormat(currentRow, operationEntries)
          doActionUpdate()
        end)

      local isLineOp = currentActionOperation.param3
        and (currentActionOperation.notation == ':line'
          or currentActionOperation.notation == ':relline'
          or currentActionOperation.notation == ':rampscale')

      createPopup(currentRow, 'param1Menu', param1Entries, currentRow.params[1].menuEntry, function(i, isSpecial)
          if not isSpecial then
            currentRow.params[1].menuEntry = i
            if operationEntries[currentRow.operationEntry].musical then
              musicalLastUnit = i
            elseif operationEntries[currentRow.operationEntry].newevent then
              currentRow.nme.chanmsg = tonumber(param1Entries[i].text)
            end
            doActionUpdate()
          end
        end,
        (paramTypes[1] == gdefs.PARAM_TYPE_METRICGRID or paramTypes[1] == gdefs.PARAM_TYPE_MUSICAL)
            and function(fun, row, source, entry)
              metricGridParam1SpecialViaType(fun, row, source, entry, false, false)
            end
          or paramTypes[1] == gdefs.PARAM_TYPE_NEWMIDIEVENT
            and newMIDIEventParam1SpecialViaType
          or currentActionOperation.param3
            and (currentActionOperation.notation == ':scaleoffset' and positionScaleOffsetParam1Special
              or isLineOp and lineParam1Special)
          or nil,
          paramTypes[1] == gdefs.PARAM_TYPE_NEWMIDIEVENT)

      createPopup(currentRow, 'param2Menu', param2Entries, currentRow.params[2].menuEntry, function(i, isSpecial)
          if not isSpecial then
            if currentActionOperation.newevent then
              currentRow.nme.posmode = i
            elseif currentActionOperation.param3 and currentActionOperation.param3.paramProc then
              currentActionOperation.param3.paramProc(currentRow, 2, i)
            end
            currentRow.params[2].menuEntry = i
            doActionUpdate()
          end
        end,
        paramTypes[2] == gdefs.PARAM_TYPE_NEWMIDIEVENT
            and newMIDIEventParam2SpecialViaType
          or (currentActionOperation.param3
            and (isLineOp and lineParam2Special
              or currentActionOperation.notation == ':thresh' and threshParam2Special))
          or nil,
          isLineOp or paramTypes[1] == gdefs.PARAM_TYPE_NEWMIDIEVENT)

      ImGui.PopID(ctx)
    end

    ImGui.EndTable(ctx)
  end

  ImGui.SetCursorPosY(ctx, restoreY)

  generateLabelOnLine('Actions', true)

  ---------------------------------------------------------------------------
  ------------------------------ ACTION BUTTONS -----------------------------

  Spacing(true)
  ImGui.Separator(ctx)

  ImGui.SetCursorPosY(ctx, ImGui.GetCursorPosY(ctx) + currentFrameHeight)

  ImGui.AlignTextToFramePadding(ctx)

  local restoreX
  restoreX, restoreY = ImGui.GetCursorPos(ctx)

  ImGui.Button(ctx, 'Apply', DEFAULT_ITEM_WIDTH / 1.25)
  if ImGui.IsItemHovered(ctx) and ImGui.IsMouseClicked(ctx, 0) then
    tx.processAction(true)
    if canReveal and focusWhenDone then
      r.SN_FocusMIDIEditor()
    end
  end

  ImGui.SameLine(ctx)

  ImGui.SetCursorPosX(ctx, ImGui.GetCursorPosX(ctx) + scaled(5))

  ImGui.Button(ctx, tx.actionScopeTable[tx.currentActionScope()].label, DEFAULT_ITEM_WIDTH * 2)
  if ImGui.IsItemHovered(ctx) and ImGui.IsMouseClicked(ctx, 0) then
    ImGui.OpenPopup(ctx, 'actionScopeMenu')
  end

  ImGui.SameLine(ctx)

  saveX = ImGui.GetCursorPosX(ctx)

  updateCurrentRect()
  generateLabel('Action Scope')

  createPopup(nil, 'actionScopeMenu', tx.actionScopeTable, tx.currentActionScope(), function(i)
      tx.setCurrentActionScope(i)
      doUpdate()
    end)

  ImGui.SameLine(ctx)

  ImGui.SetCursorPosX(ctx, saveX + scaled(5))

  local scopeNotation = tx.actionScopeTable[tx.currentActionScope()].notation
  local isSelectScope = scopeNotation:match('select') or scopeNotation:match('delete')

  if isSelectScope then ImGui.BeginDisabled(ctx) end

  local scopeFlagsLabel = tx.actionScopeFlagsTable[tx.currentActionScopeFlags()].label
  if tx.getWantsStripRepetitions() then
    scopeFlagsLabel = scopeFlagsLabel .. ' [F]'
  end
  local moveCCsMode = tx.getMoveCCsWithNotes()
  if moveCCsMode == 'never' then
    scopeFlagsLabel = scopeFlagsLabel .. ' [M-]'
  elseif moveCCsMode == 'always' then
    scopeFlagsLabel = scopeFlagsLabel .. ' [M+]'
  end
  ImGui.Button(ctx, scopeFlagsLabel, DEFAULT_ITEM_WIDTH * 2.5)
  if ImGui.IsItemHovered(ctx) and ImGui.IsMouseClicked(ctx, 0) then
    ImGui.OpenPopup(ctx, 'actionScopeFlagsMenu')
  end

  ImGui.SameLine(ctx)

  updateCurrentRect()

  generateLabel('Post-Action')

  if isSelectScope then ImGui.EndDisabled(ctx) end

  createPopup(nil, 'actionScopeFlagsMenu', tx.actionScopeFlagsTable, tx.currentActionScopeFlags(),
    function(i)
      tx.setCurrentActionScopeFlags(i)
      doUpdate()
    end,
    function(fun, row)
      local ret, v = ImGui.Checkbox(ctx, 'Strip CC Repetitions', tx.getWantsStripRepetitions())
      if ret then
        tx.setWantsStripRepetitions(v)
        doUpdate()
      end
      ImGui.Separator(ctx)
      ImGui.Text(ctx, 'Move CCs with Notes:')
      local curMode = tx.getMoveCCsWithNotes()
      for _, opt in ipairs({ { nil, 'Follow REAPER (CC sel. follows note sel.)' }, { 'never', 'Never' }, { 'always', 'Always (ignore selection)' } }) do
        if ImGui.RadioButton(ctx, opt[2], curMode == opt[1]) then
          tx.setMoveCCsWithNotes(opt[1])
          doUpdate()
        end
      end
    end
  )

  ImGui.PopStyleColor(ctx, 4)

  ImGui.NewLine(ctx)
  Spacing()
  Spacing(true)

  local presetButtonBottom = ImGui.GetCursorPosY(ctx)
  ImGui.Button(ctx, '...', currentFontWidth + scaled(10))
  local _, presetButtonHeight = ImGui.GetItemRectSize(ctx)
  presetButtonBottom = presetButtonBottom + presetButtonHeight
  if ImGui.IsItemHovered(ctx) and ImGui.IsMouseClicked(ctx, 0) then
    if not tg.dirExists(presetPath) then r.RecursiveCreateDirectory(presetPath, 0) end
    presetFolders = enumerateTransformerPresets(presetPath, true)
    ImGui.OpenPopup(ctx, '##presetfolderselect')
  end

  ImGui.SameLine(ctx)
  saveX, saveY = ImGui.GetCursorPos(ctx)

  if presetSubPath then
    ImGui.NewLine(ctx)
    ImGui.Indent(ctx)
    local str = string.gsub(presetSubPath, presetPath, '')
    ImGui.TextColored(ctx, 0x00AAFFFF, '-> ' .. str)
  end

  if ImGui.BeginPopup(ctx, '##presetfolderselect', ImGui.WindowFlags_NoMove) then
    ImGui.TextDisabled(ctx, 'Select destination folder...')

    ImGui.Spacing(ctx)
    ImGui.Separator(ctx)
    ImGui.Spacing(ctx)

    ImGui.PushStyleColor(ctx, ImGui.Col_FrameBg, 0x00000000)
    ImGui.PushStyleColor(ctx, ImGui.Col_FrameBgHovered, 0x00000000)
    ImGui.PushStyleColor(ctx, ImGui.Col_FrameBgActive, 0x00000000)
    ImGui.PushStyleColor(ctx, ImGui.Col_HeaderHovered, hoverAlphaCol)
    ImGui.PushStyleColor(ctx, ImGui.Col_HeaderActive, activeAlphaCol)

    generatePresetMenu(presetFolders, presetPath, nil, nil, true)

    if canReveal then
      ImGui.Spacing(ctx)
      ImGui.Separator(ctx)
      ImGui.Spacing(ctx)
      local rv = ImGui.Selectable(ctx, 'Manage Presets...', false)
      if rv then
        r.CF_ShellExecute(presetPath) -- try this until it breaks
        ImGui.CloseCurrentPopup(ctx)
      end
    end

    ImGui.PopStyleColor(ctx, 5)

    ImGui.EndPopup(ctx)
  end

  local createNewFolder, folderName = handleNewFolderCreationDialog('Create New Folder', 'New Folder Name')
  if createNewFolder then
    local newPath = newFolderParentPath .. '/' .. folderName
    if r.RecursiveCreateDirectory(newPath, 0) ~= 0 then
      presetSubPath = newPath ~= presetPath and newPath or nil
      doFindUpdate()
    else
      -- some kind of status message
    end
  end

  local buttonClickSave = false

  ImGui.SetCursorPos(ctx, saveX, saveY)
  ImGui.Button(ctx, (optDown or presetInputDoesScript) and 'Export Script...' or 'Save Preset...', DEFAULT_ITEM_WIDTH * 1.5)
  if (not presetInputVisible and ImGui.IsItemHovered(ctx) and ImGui.IsMouseClicked(ctx, 0)) or refocusInput then
    presetInputVisible = true
    presetInputDoesScript = optDown
    refocusInput = false
    ImGui.SetKeyboardFocusHere(ctx)
  elseif presetInputVisible and ImGui.IsItemHovered(ctx) and ImGui.IsMouseClicked(ctx, 0) then
    buttonClickSave = true
  end

  local function handleOKDialog(title, text)
    local rv = false
    local retval = 0
    local doOK = false

    ImGui.PushFont(ctx, fontInfo.large)
    ImGui.PushStyleColor(ctx, ImGui.Col_PopupBg, 0x333355FF)

    if inOKDialog then
      positionModalWindow(currentFrameHeight / 2)
      ImGui.OpenPopup(ctx, title)
    elseif ImGui.IsKeyPressed(ctx, ImGui.Key_Enter
      or ImGui.IsKeyPressed(ctx, ImGui.Key_KeypadEnter)) then
        doOK = true
    end

    if ImGui.BeginPopupModal(ctx, title, true, ImGui.WindowFlags_TopMost | ImGui.WindowFlags_NoMove) then
      if ImGui.IsKeyPressed(ctx, ImGui.Key_Escape) then
        ImGui.CloseCurrentPopup(ctx)
        handledEscape = true
        refocusInput = true
      end
      if ImGui.IsWindowAppearing(ctx) then ImGui.SetKeyboardFocusHere(ctx) end
      ImGui.Spacing(ctx)
      ImGui.Text(ctx, text)
      ImGui.Spacing(ctx)
      if ImGui.Button(ctx, 'Cancel') then
        rv = true
        retval = 0
        ImGui.CloseCurrentPopup(ctx)
      end

      ImGui.SameLine(ctx)
      if ImGui.Button(ctx, 'OK') or doOK then
        rv = true
        retval = 1
        ImGui.CloseCurrentPopup(ctx)
      end
      ImGui.SetItemDefaultFocus(ctx)

      ImGui.EndPopup(ctx)
    end
    ImGui.PopFont(ctx)
    ImGui.PopStyleColor(ctx)

    inOKDialog = false

    return rv, retval
  end

  local function presetPathAndFilenameFromLastInput()
    local path
    local buf = presetNameTextBuffer
    if not buf:match('%' .. presetExt .. '$') then buf = buf .. presetExt end

    if not tg.dirExists(presetPath) then r.RecursiveCreateDirectory(presetPath, 0) end

    path = (presetSubPath and presetSubPath or presetPath) .. '/' .. buf
    return path, buf
  end

  local function doSavePreset(path, fname)
    local saved, scriptPath = tx.savePreset(path, { script = presetInputDoesScript, ignoreSelectionInArrangeView = scriptIgnoreSelectionInArrangeView, scriptPrefix = scriptPrefix })
    statusMsg = (saved and 'Saved' or 'Failed to save') .. (presetInputDoesScript and ' + export' or '') .. ' ' .. fname
    statusTime = r.time_precise()
    statusContext = 2
    if saved then
      fname = fname:gsub('%' .. presetExt .. '$', '')
      presetLabel = fname
      if saved and presetInputDoesScript and scriptPath then
        if scriptWritesMainContext then
          r.AddRemoveReaScript(true, 0, scriptPath, true)
        end
        if scriptWritesMIDIContexts then
          r.AddRemoveReaScript(true, 32060, scriptPath, false)
          r.AddRemoveReaScript(true, 32061, scriptPath, false)
          r.AddRemoveReaScript(true, 32062, scriptPath, false)
        end
      end
      doFindUpdate()
    else
      presetLabel = ''
    end
    presetIsEdited = false
  end

  local function manageSaveAndOverwrite(pathFn, saveFn, statusCtx, suppressOverwrite)
    if inOKDialog then
      if not presetNameTextBuffer or presetNameTextBuffer == '' then
        statusMsg = 'Name must contain at least 1 character'
        statusTime = r.time_precise()
        statusContext = statusCtx
        inOKDialog = false
        return
      end
      local path, fname = pathFn()
      if not path then
        statusMsg = 'Could not find or create directory'
        statusTime = r.time_precise()
        statusContext = statusCtx
      elseif suppressOverwrite or not tg.filePathExists(path) then
        saveFn(path, fname)
        inOKDialog = false
      end
    end

    if tg.isValidString(presetNameTextBuffer) then
      local okrv, okval = handleOKDialog('Overwrite File?', 'Overwrite file '..presetNameTextBuffer..'?')
      if okrv then
        if okval == 1 then
          local path, fname = pathFn()
          saveFn(path, fname)
          ImGui.CloseCurrentPopup(ctx)
        end
      end
    end
  end

  if statusContext == 2 then
    presetInputVisible = false
    presetInputDoesScript = false
  end

  ImGui.SameLine(ctx)
  saveX, saveY = ImGui.GetCursorPos(ctx)

  if presetInputVisible then
    if not scriptOptionsOpen and ImGui.IsKeyPressed(ctx, ImGui.Key_Escape) then
      presetInputVisible = false
      presetInputDoesScript = false
      handledEscape = true
    end

    -- clamp the row to the left of the notes panel: overlapping items would steal its hover
    -- (restoreX is still the left margin here, it gets offset to the notes panel below)
    local sectionButtonWidth = DEFAULT_ITEM_WIDTH * 1.5
    local itemSpacingX = ImGui.GetStyleVar(ctx, ImGui.StyleVar_ItemSpacing)
    local rowWidth = (restoreX + 60 * currentFontWidth) - ImGui.GetCursorPosX(ctx) - scaled(10)
    local inputWidth = math.min(2.5 * DEFAULT_ITEM_WIDTH,
                                presetInputDoesScript and (rowWidth - sectionButtonWidth - itemSpacingX) or rowWidth)

    ImGui.SetNextItemWidth(ctx, math.max(inputWidth, DEFAULT_ITEM_WIDTH))
    if refocusOnNextIteration then
      ImGui.SetKeyboardFocusHere(ctx)
      refocusOnNextIteration = false
    end
    local retval, buf = ImGui.InputTextWithHint(ctx, '##presetname', 'Untitled', presetNameTextBuffer, inputFlag)
    local deactivated = ImGui.IsItemDeactivated(ctx)
    if deactivated and (not refocusField or buttonClickSave) then
      local complete = buttonClickSave or completionKeyPress()
      if ImGui.IsKeyPressed(ctx, ImGui.Key_Escape)
        or not complete
      then
        presetInputVisible = false
        presetInputDoesScript = false
        handledEscape = true
      else
        presetNameTextBuffer = buf
        inOKDialog = true
      end
      inTextInput = false
    else
      presetNameTextBuffer = buf
      inOKDialog = false
      if retval then inTextInput = true end
    end

    if refocusField then
      refocusField = false
    end

    if presetInputDoesScript then
      -- options live in a popup: this row can't grow vertically, the window height is fixed
      ImGui.SameLine(ctx)
      local sectionLabel = scriptWritesMainContext
        and (scriptWritesMIDIContexts and 'Main+MIDI' or 'Main')
        or (scriptWritesMIDIContexts and 'MIDI' or 'No Section')
      ImGui.Button(ctx, sectionLabel, sectionButtonWidth)
      if ImGui.IsItemHovered(ctx) then
        refocusField = true -- clicking off the name field mustn't dismiss it
        inOKDialog = false
        if ImGui.IsMouseClicked(ctx, 0) then
          ImGui.OpenPopup(ctx, '##scriptoptions')
        end
      end
    end
    manageSaveAndOverwrite(presetPathAndFilenameFromLastInput, doSavePreset, 2)
  end

  -- submitted unconditionally: an open popup which stops being submitted blocks hover window-wide
  local scriptOptionsWasOpen = scriptOptionsOpen
  scriptOptionsOpen = false

  if ImGui.BeginPopup(ctx, '##scriptoptions', ImGui.WindowFlags_NoMove) then
    scriptOptionsOpen = true
    refocusField = true -- the name field is inactive while we're up here, keep it alive
    inOKDialog = false

    if ImGui.IsKeyPressed(ctx, ImGui.Key_Escape) then
      ImGui.CloseCurrentPopup(ctx)
      handledEscape = true
    end

    ImGui.TextDisabled(ctx, 'Add script to section...')
    ImGui.Spacing(ctx)

    local rv, sel = ImGui.Checkbox(ctx, 'Main', scriptWritesMainContext)
    if rv then
      scriptWritesMainContext = sel
      r.SetExtState(scriptID, 'scriptWritesMainContext', scriptWritesMainContext and '1' or '0', true)
    end

    rv, sel = ImGui.Checkbox(ctx, 'MIDI Editor', scriptWritesMIDIContexts)
    if rv then
      scriptWritesMIDIContexts = sel
      r.SetExtState(scriptID, 'scriptWritesMIDIContexts', scriptWritesMIDIContexts and '1' or '0', true)
    end

    ImGui.Spacing(ctx)
    ImGui.Separator(ctx)
    ImGui.Spacing(ctx)

    rv, sel = ImGui.Checkbox(ctx, 'Ignore Selection in Arrange View', scriptIgnoreSelectionInArrangeView)
    if rv then
      scriptIgnoreSelectionInArrangeView = sel -- not persistent
    end

    ImGui.EndPopup(ctx)
  end

  if scriptOptionsWasOpen and not scriptOptionsOpen then
    refocusField = true
    refocusOnNextIteration = true
  end

  restoreX = restoreX + 60 * currentFontWidth
  ImGui.SetCursorPos(ctx, restoreX, restoreY)

  local windowSizeX = ImGui.GetWindowSize(ctx)

  if not presetNotesViewEditor then
    ImGui.BeginGroup(ctx)

    -- hit-test the whole panel, not the text item: IsItemHovered() on an id-less item is false
    -- whenever anything else holds hover/active, and only the glyphs themselves were clickable
    local nx1, ny1 = vx + restoreX, vy + restoreY
    local nx2, ny2 = vx + windowSizeX - 20, vy + presetButtonBottom
    local notesHovered = ImGui.IsWindowHovered(ctx) and ImGui.IsMouseHoveringRect(ctx, nx1, ny1, nx2, ny2)
    if notesHovered and ImGui.GetMouseClickedCount(ctx, 0) > 1 then
      presetNotesViewEditor = true
      justChanged = true
    end
    if notesHovered then -- nothing else says this area is clickable
      ImGui.DrawList_AddRect(ImGui.GetWindowDrawList(ctx), nx1, ny1, nx2, ny2, 0xFFFFFF3F, 2)
    end

    local noBuf = not tg.isValidString(presetNotesBuffer) -- nil buffer must still show the hint
    if noBuf then ImGui.PushStyleColor(ctx, ImGui.Col_Text, 0xFFFFFF7F) end
    ImGui.SetCursorPos(ctx, restoreX + (framePaddingX / 2), restoreY + (framePaddingY / 2))
    ImGui.AlignTextToFramePadding(ctx)
    ImGui.TextWrapped(ctx, noBuf and 'Double-Click To Edit Preset Notes' or presetNotesBuffer)
    if noBuf then ImGui.PopStyleColor(ctx) end
    ImGui.SetCursorPos(ctx, restoreX, restoreY)
    ImGui.EndGroup(ctx)
    updateCurrentRect()
  else
    if justChanged then ImGui.SetKeyboardFocusHere(ctx) end
    local retval, buf = ImGui.InputTextMultiline(ctx, '##presetnotes', presetNotesBuffer or '', windowSizeX - restoreX - 20, presetButtonBottom - restoreY, inputFlag)
    if justChanged and ImGui.IsItemActivated(ctx) then
      justChanged = false
    end
    local deactivated = ImGui.IsItemDeactivated(ctx)
    if deactivated and not completionKeyPress() then
      if ImGui.IsKeyPressed(ctx, ImGui.Key_Escape) then
        handledEscape = true -- don't revert the buffer if escape was pressed, use whatever's in there. causes a momentary flicker
      else
        if buf:gsub('%s+', '') == '' then buf = '' end
        setPresetNotesBuffer(buf)
      end
      presetNotesViewEditor = false
      inTextInput = false
    else
      if retval then inTextInput = true end
      if buf:gsub('%s+', '') == '' then buf = '' end
      setPresetNotesBuffer(buf)
    end
    updateCurrentRect()
  end

  generateLabel('Preset Notes')

  local function handleStatus()
    if statusMsg ~= '' and statusTime then
      if r.time_precise() - statusTime > 3 then statusTime = nil statusMsg = '' statusContext = 0
      else
        ImGui.AlignTextToFramePadding(ctx)
        ImGui.Text(ctx, statusMsg)
      end
    end
  end

  ImGui.SetCursorPos(ctx, saveX, saveY)
  handleStatus()

  function PresetMatches(sourceEntry, filter, onlyFolders)
    if (sourceEntry.sub and (onlyFolders or PresetSubMenuMatches(sourceEntry.sub, filter)))
      or not sourceEntry.sub and
        (not filter
        or filter == ''
        or string.match(string.lower(sourceEntry.label), filter))
    then
      return true
    end
    return false
  end

  function PresetSubMenuMatches(source, filter)
    for i = 1, #source do
      if PresetMatches(source[i], filter) then
        return true
      end
    end
    return false
  end

  if ImGui.BeginPopup(ctx, 'openPresetMenu', ImGui.WindowFlags_NoMove) then
    if ImGui.IsKeyPressed(ctx, ImGui.Key_Escape) then
      if ImGui.IsPopupOpen(ctx, 'openPresetMenu', ImGui.PopupFlags_AnyPopupId + ImGui.PopupFlags_AnyPopupLevel) then
        ImGui.CloseCurrentPopup(ctx)
        handledEscape = true
      end
    end

    if ImGui.IsWindowAppearing(ctx) then
      ImGui.SetKeyboardFocusHere(ctx)
    end
    local rv, buf = ImGui.InputTextWithHint(ctx, '##presetFilter', 'Filter...', filterPresetsBuffer)
    if rv then
      filterPresetsBuffer = buf
    end

    ImGui.Spacing(ctx)
    ImGui.Separator(ctx)
    ImGui.Spacing(ctx)

    ImGui.PushStyleColor(ctx, ImGui.Col_FrameBg, 0x00000000)
    ImGui.PushStyleColor(ctx, ImGui.Col_FrameBgHovered, 0x00000000)
    ImGui.PushStyleColor(ctx, ImGui.Col_FrameBgActive, 0x00000000)
    ImGui.PushStyleColor(ctx, ImGui.Col_HeaderHovered, hoverAlphaCol)
    ImGui.PushStyleColor(ctx, ImGui.Col_HeaderActive, activeAlphaCol)

    generatePresetMenu(presetTable, presetPath, nil, string.lower(filterPresetsBuffer))

    if canReveal then
      ImGui.Spacing(ctx)
      ImGui.Separator(ctx)
      ImGui.Spacing(ctx)
      local rv = ImGui.Selectable(ctx, 'Manage Presets...', false)
      if rv then
        r.CF_ShellExecute(presetPath) -- try this until it breaks
        ImGui.CloseCurrentPopup(ctx)
      end
    end

    ImGui.PopStyleColor(ctx, 5)

    ImGui.EndPopup(ctx)
  end

  handleKeys(handledEscape)

  -- if recalcEventTimes or recalcSelectionTimes then canProcess = true end
  if NewHasTable then NewHasTable = false end
end

-----------------------------------------------------------------------------
--------------------------------- CLEANUP -----------------------------------

local function doClose()
  ImGui.Detach(ctx, fontInfo.large)
  ImGui.Detach(ctx, fontInfo.small)
  ImGui.Detach(ctx, fontInfo.smaller)
  ImGui.Detach(ctx, canonicalFont)
  if disabledAutoOverlap then
    gooseAutoOverlap()
  end
end

local function onCrash(err)
  if disabledAutoOverlap then
    gooseAutoOverlap()
  end
  r.ShowConsoleMsg(err .. '\n' .. debug.traceback() .. '\n')
  shutdown()
end

-----------------------------------------------------------------------------
----------------------------- WSIZE/FONTS JUNK ------------------------------

local function updateWindowPosition()
  local curWindowWidth, curWindowHeight = ImGui.GetWindowSize(ctx)
  local curWindowLeft, curWindowTop = ImGui.GetWindowPos(ctx)

  if dockID ~= 0 then
    local styleWidth, styleHeight = ImGui.GetStyleVar(ctx, ImGui.StyleVar_WindowMinSize)
    if curWindowWidth == styleWidth and curWindowHeight == styleHeight then
      curWindowWidth = windowInfo.width
      curWindowHeight = windowInfo.height
    end
  end

  if not windowInfo.wantsResize
    and (windowInfo.wantsResizeUpdate
      or curWindowWidth ~= windowInfo.width
      or curWindowHeight ~= windowInfo.height
      or curWindowLeft ~= windowInfo.left
      or curWindowTop ~= windowInfo.top)
  then
    if dockID == 0 then
      r.SetExtState(scriptID, 'windowRect', math.floor(curWindowLeft)..','..math.floor(curWindowTop)..','..math.floor(curWindowWidth)..','..math.floor(curWindowHeight), true)
    end
    windowInfo.left, windowInfo.top, windowInfo.width, windowInfo.height = curWindowLeft, curWindowTop, curWindowWidth, curWindowHeight
    windowInfo.wantsResizeUpdate = false
  end

  local isDocked = ImGui.IsWindowDocked(ctx)
  if isDocked then
    local curDockID = ImGui.GetWindowDockID(ctx)
    if dockID ~= curDockID then
      dockID = curDockID
      r.SetExtState(scriptID, 'dockID', tostring(math.floor(dockID)), true)
    end
  elseif dockID ~= 0 then
    dockID = 0
    r.DeleteExtState(scriptID, 'dockID', true)
  end
end

local function initializeWindowPosition()
  local wLeft = 100
  local wTop = 100
  local wWidth = windowInfo.defaultWidth
  local wHeight = windowInfo.defaultHeight
  if r.HasExtState(scriptID, 'windowRect') then
    local rectStr = r.GetExtState(scriptID, 'windowRect')
    local rectTab = {}
    for word in string.gmatch(rectStr, '([^,]+)') do
      table.insert(rectTab, word)
    end
    if rectTab[1] then wLeft = rectTab[1] end
    if rectTab[2] then wTop = rectTab[2] end
    if rectTab[3] then wWidth = rectTab[3] end
    if rectTab[4] then wHeight = rectTab[4] end
  end
  return wLeft, wTop, wWidth, wHeight
end

local function updateOneFont(name)
  if not fontInfo[name] then return end

  local newFontSize = math.floor(fontInfo[name..'DefaultSize'] * canvasScale)
  if newFontSize < 1 then newFontSize = 1 end
  local fontSize = fontInfo[name..'Size']

  if newFontSize ~= fontSize then
    ImGui.Detach(ctx, fontInfo[name])
    fontInfo[name] = ImGui.CreateFont(fontStyle, newFontSize)
    ImGui.Attach(ctx, fontInfo[name])
    fontInfo[name..'Size'] = newFontSize
    winHeight = nil
  end
end

local function updateFonts()
  updateOneFont('large')
  updateOneFont('small')
  updateOneFont('smaller')
end

local function openWindow()
  local windowSizeFlag = ImGui.Cond_Appearing
  if windowInfo.wantsResize then
    windowSizeFlag = 0
  end
  if dockID == 0 then
    ImGui.SetNextWindowSize(ctx, windowInfo.width, windowInfo.height, windowSizeFlag)
    ImGui.SetNextWindowPos(ctx, windowInfo.left, windowInfo.top, windowSizeFlag)
  end
  if windowInfo.wantsResize then
    windowInfo.wantsResize = false
    windowInfo.wantsResizeUpdate = true
  end

  ImGui.SetNextWindowBgAlpha(ctx, 1.0)

  if not winHeight then
    ImGui.PushFont(ctx, fontInfo.large)
    winHeight = ImGui.GetFrameHeightWithSpacing(ctx) * 19
    ImGui.PushFont(ctx, fontInfo.small)
    winHeight = winHeight + (ImGui.GetFrameHeightWithSpacing(ctx) * 9)
    ImGui.PopFont(ctx)
    winHeight = winHeight + ((fontInfo.largeSize - CANONICAL_FONTSIZE_LARGE) * 5)
    ImGui.PopFont(ctx)
  end

  ImGui.SetNextWindowSizeConstraints(ctx, windowInfo.defaultWidth, winHeight, windowInfo.defaultWidth * 3, winHeight)

  ImGui.PushFont(ctx, fontInfo.small)
  ImGui.SetNextWindowDockID(ctx, ~0, ImGui.Cond_Appearing) --, ImGui.Cond_Appearing) -- TODO docking
  local visible, open = ImGui.Begin(ctx, titleBarText .. '###' .. scriptID, true,
                                        ImGui.WindowFlags_TopMost
                                      + ImGui.WindowFlags_NoScrollWithMouse
                                      + ImGui.WindowFlags_NoScrollbar
                                      + ImGui.WindowFlags_NoSavedSettings)

  if ImGui.IsWindowDocked(ctx) then
    ImGui.Text(ctx, titleBarText)
    ImGui.Separator(ctx)
  end
  ImGui.PopFont(ctx)

  if ImGui.IsWindowAppearing(ctx) then
    viewPort = ImGui.GetWindowViewport(ctx)
  end

  return visible, open
end

-----------------------------------------------------------------------------
-------------------------------- MAIN LOOP ----------------------------------

local prepped = false

local function loop()

  if isClosing then
    doClose()
    return
  end

  canvasScale = windowInfo.width / windowInfo.defaultWidth
  if canvasScale > 2 then canvasScale = 2 end

  updateFonts()

  local visible, open = openWindow()
  if visible then
    ImGui.PushFont(ctx, fontInfo.large)

    if not prepped then
      ImGui.PushFont(ctx, canonicalFont)
      canonicalFontWidth = ImGui.CalcTextSize(ctx, '0', nil, nil)
      currentFontWidth = canonicalFontWidth
      currentFrameHeight = ImGui.GetFrameHeight(ctx)
      currentFrameHeightEx = ImGui.GetFrameHeightWithSpacing(ctx)
      currentFrameHeightEx = currentFrameHeight + math.ceil(((currentFrameHeightEx - currentFrameHeight) / 2) + 0.5)
      ImGui.PopFont(ctx)
      prepped = true
    else
      currentFontWidth = ImGui.CalcTextSize(ctx, '0', nil, nil)
      DEFAULT_ITEM_WIDTH = 10 * currentFontWidth -- (currentFontWidth / canonicalFontWidth)
      currentFrameHeight = ImGui.GetFrameHeight(ctx)
      currentFrameHeightEx = ImGui.GetFrameHeightWithSpacing(ctx)
      currentFrameHeightEx = currentFrameHeight + math.ceil(((currentFrameHeightEx - currentFrameHeight) / 2) + 0.5)
      fontWidScale = currentFontWidth / canonicalFontWidth
    end

    ImGui.BeginGroup(ctx)
    windowFn()
    ImGui.SetCursorPos(ctx, 0, 0)
    local ww, wh = ImGui.GetContentRegionMax(ctx)
    ImGui.Dummy(ctx, ww, wh)
    ImGui.EndGroup(ctx)

    -- handle drag and drop of preset files using the entire frame
    if ImGui.BeginDragDropTarget(ctx) then
      if ImGui.AcceptDragDropPayloadFiles(ctx) then
        local retdrag, filedrag = ImGui.GetDragDropPayloadFile(ctx, 0)
        if retdrag and string.match(filedrag, presetExt .. '$') then
          local success, notes, ignoreSelectInArrange = tx.loadPreset(filedrag)
          if success then
            presetLabel = string.match(filedrag, '.*[/\\](.*)' .. presetExt)
            presetIsEdited = false
            endPresetLoad(presetLabel, notes, ignoreSelectInArrange)
          end
        end
      end
      ImGui.EndDragDropTarget(ctx)
    end

    ImGui.PopFont(ctx)

    updateWindowPosition()

    renderQuantizeChildWindow()

    ImGui.End(ctx)
  end

  if not open then
    isClosing = true -- will close out on the next frame
  end

  r.defer(function() xpcall(loop, onCrash) end)
end

-----------------------------------------------------------------------------
--------------------------------- STARTUP -----------------------------------

prepRandomShit()
prepWindowAndFont()
windowInfo.left, windowInfo.top, windowInfo.width, windowInfo.height = initializeWindowPosition()
initGrooveBrowserState()
r.defer(function() xpcall(loop, onCrash) end)
r.atexit(shutdown)

-----------------------------------------------------------------------------
----------------------------------- FIN -------------------------------------
