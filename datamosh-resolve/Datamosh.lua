--[[
  Datamosh pour DaVinci Resolve Studio (Workspace > Scripts > Edit > Datamosh)

  1. Rend la plage choisie de la timeline en ProRes 422 HQ (render queue de Resolve).
  2. Appelle mosh_engine.py : ré-encodage MPEG-4, suppression des I-frames / répétition
     de P-frames directement dans le flux compressé, décodage du flux cassé.
  3. Importe le résultat dans le bin « Datamosh » et le pose sur une nouvelle piste vidéo,
     exactement au-dessus de la plage d'origine.
]]

local HOME = os.getenv("HOME")
local ENGINE = HOME .. "/Library/Application Support/Datamosh/mosh_engine.py"
local OUTROOT = HOME .. "/Movies/Datamosh"

local function q(s) return "'" .. tostring(s):gsub("'", "'\\''") .. "'" end
local function exists(p) local f = io.open(p, "rb"); if f then f:close(); return true end; return false end
local function first_existing(list) for _, p in ipairs(list) do if exists(p) then return p end end end

local PYTHON = first_existing({ "/opt/homebrew/bin/python3", "/usr/local/bin/python3", "/usr/bin/python3" })
local FFMPEG = first_existing({ "/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg" })

local resolve = resolve or Resolve()
local project = resolve:GetProjectManager():GetCurrentProject()
local timeline = project and project:GetCurrentTimeline()

local FPS_EXACT = { ["23.976"] = "24000/1001", ["29.97"] = "30000/1001", ["47.952"] = "48000/1001",
                    ["59.94"] = "60000/1001", ["119.88"] = "120000/1001" }

local function tc_to_frames(tc, fps)
  local h, m, s, f = tc:match("(%d+)[:;](%d+)[:;](%d+)[:;%.](%d+)")
  h, m, s, f = tonumber(h), tonumber(m), tonumber(s), tonumber(f)
  local nominal = math.floor(fps + 0.5)
  local total = (h * 3600 + m * 60 + s) * nominal + f
  if tc:find(";") then -- drop frame
    local d = (nominal == 60) and 4 or 2
    local tm = h * 60 + m
    total = total - d * (tm - math.floor(tm / 10))
  end
  return total
end

local function find_prores_codec()
  local codecs = project:GetRenderCodecs("mov") or {}
  for desc, name in pairs(codecs) do
    if tostring(name) == "ProRes422HQ" or tostring(desc):find("422 HQ") then return name end
  end
  return "ProRes422HQ"
end

local function get_or_make_bin(mp, name)
  local root = mp:GetRootFolder()
  for _, f in pairs(root:GetSubFolderList() or {}) do
    if f:GetName() == name then return f end
  end
  return mp:AddSubFolder(root, name)
end

-- --------------------------------------------------------------------------- UI
local ui = fu.UIManager
local disp = bmd.UIDispatcher(ui)
local win = disp:AddWindow({
  ID = "MoshWin", WindowTitle = "Datamosh", Geometry = { 200, 200, 460, 470 },
}, ui:VGroup{
  ui:Label{ Text = "<b>Plage</b>" },
  ui:ComboBox{ ID = "Range" },
  ui:HGroup{
    ui:Label{ Text = "Images avant la tête" }, ui:SpinBox{ ID = "Pre", Minimum = 1, Maximum = 10000, Value = 12 },
    ui:Label{ Text = "après" }, ui:SpinBox{ ID = "Post", Minimum = 1, Maximum = 10000, Value = 48 },
  },
  ui:Label{ Text = "<b>Effets</b>" },
  ui:CheckBox{ ID = "Bloom", Text = "Bloom : supprimer les I-frames (le plan suivant coule sur le précédent)", Checked = true },
  ui:HGroup{
    ui:CheckBox{ ID = "Glide", Text = "Glide : répéter la P-frame sous la tête de lecture", Checked = false },
    ui:SpinBox{ ID = "Repeat", Minimum = 1, Maximum = 2000, Value = 30, Suffix = " fois" },
  },
  ui:CheckBox{ ID = "Keep", Text = "Conserver la durée d'origine", Checked = true },
  ui:HGroup{
    ui:Label{ Text = "Qualité MPEG-4 (1 = net, 10 = très dégradé)" },
    ui:SpinBox{ ID = "Quality", Minimum = 1, Maximum = 31, Value = 2 },
  },
  ui:Button{ ID = "Go", Text = "Mosher", MinimumSize = { 10, 36 } },
  ui:TextEdit{ ID = "Log", ReadOnly = true, Text = "" },
})
local itm = win:GetItems()
itm.Range:AddItem("Autour de la tête de lecture (transition sur une coupe)")
itm.Range:AddItem("Clip sous la tête de lecture")

local function log(msg) itm.Log:Append(msg); print(msg) end

-- ----------------------------------------------------------------------- action
local function run()
  if not timeline then return log("Aucune timeline ouverte.") end
  if not PYTHON then return log("python3 introuvable. Installe-le : brew install python") end
  if not FFMPEG then return log("ffmpeg introuvable. Installe-le : brew install ffmpeg") end
  if not exists(ENGINE) then return log("Moteur absent : " .. ENGINE .. "\nRelance install.sh.") end
  if not itm.Bloom.Checked and not itm.Glide.Checked then return log("Coche au moins un effet.") end

  local fps_str = tostring(timeline:GetSetting("timelineFrameRate"))
  local fps = tonumber(fps_str)
  local head = tc_to_frames(timeline:GetCurrentTimecode(), fps)

  local a, b -- plage absolue [a, b] incluse
  if itm.Range.CurrentIndex == 0 then
    a, b = head - itm.Pre.Value, head + itm.Post.Value - 1
  else
    local clip = timeline:GetCurrentVideoItem()
    if not clip then return log("Pas de clip sous la tête de lecture.") end
    a, b = clip:GetStart(), clip:GetEnd() - 1
  end
  a = math.max(a, timeline:GetStartFrame())
  b = math.min(b, timeline:GetEndFrame() - 1)
  if b <= a then return log("Plage vide.") end

  local stamp = os.date("%Y%m%d_%H%M%S")
  local dir = OUTROOT .. "/" .. project:GetName():gsub("[/:]", "_")
  os.execute("mkdir -p " .. q(dir))
  local srcName = "src_" .. stamp
  local outPath = dir .. "/mosh_" .. stamp .. ".mov"

  -- 1. Rendu de la plage
  log(string.format("Rendu des images %d → %d (%d images)…", a, b, b - a + 1))
  project:SetCurrentRenderMode(1)
  project:SetCurrentRenderFormatAndCodec("mov", find_prores_codec())
  project:SetRenderSettings({
    SelectAllFrames = false, MarkIn = a, MarkOut = b,
    TargetDir = dir, CustomName = srcName,
    ExportVideo = true, ExportAudio = false,
  })
  local job = project:AddRenderJob()
  if not job then return log("Impossible de créer le job de rendu.") end
  project:StartRendering(job)
  while project:IsRenderingInProgress() do bmd.wait(0.3) end
  project:DeleteRenderJob(job)
  local srcPath = dir .. "/" .. srcName .. ".mov"
  if not exists(srcPath) then return log("Rendu introuvable : " .. srcPath) end

  -- 2. Datamosh
  local args = { q(PYTHON), q(ENGINE), q(srcPath), q(outPath),
                 "--fps", q(FPS_EXACT[fps_str] or fps_str),
                 "--quality", tostring(itm.Quality.Value), "--ffmpeg", q(FFMPEG) }
  if itm.Bloom.Checked then table.insert(args, "--bloom") end
  if itm.Glide.Checked then
    local idx = math.max(1, math.min(head - a, b - a))
    table.insert(args, "--glide " .. idx .. ":" .. itm.Repeat.Value)
  end
  if not itm.Keep.Checked then table.insert(args, "--free-length") end
  log("Datamosh en cours…")
  local p = io.popen(table.concat(args, " ") .. " 2>&1")
  local out = p:read("*a"); p:close()
  if not exists(outPath) then return log("Échec du moteur :\n" .. out) end
  log(out)
  os.remove(srcPath)

  -- 3. Import + placement au-dessus de la plage
  local mp = project:GetMediaPool()
  mp:SetCurrentFolder(get_or_make_bin(mp, "Datamosh"))
  local items = mp:ImportMedia({ outPath })
  if not items or not items[1] then return log("Import impossible : " .. outPath) end
  local item = items[1]
  local n = tonumber(item:GetClipProperty("Frames")) or (b - a + 1)
  timeline:AddTrack("video")
  local track = timeline:GetTrackCount("video")
  local placed = mp:AppendToTimeline({ {
    mediaPoolItem = item, startFrame = 0, endFrame = n - 1,
    trackIndex = track, recordFrame = a, mediaType = 1,
  } })
  if placed and placed[1] then
    log("Terminé : posé sur V" .. track .. ".\n" .. outPath)
  else
    log("Fichier importé dans le bin Datamosh, mais placement automatique refusé. Glisse-le à la main.\n" .. outPath)
  end
end

function win.On.Go.Clicked(ev)
  itm.Go.Enabled = false
  local ok, err = pcall(run)
  if not ok then log("Erreur : " .. tostring(err)) end
  itm.Go.Enabled = true
end
function win.On.MoshWin.Close(ev) disp:ExitLoop() end

win:Show()
disp:RunLoop()
win:Hide()
