local version = nExBot.version or "0.0.0"

UI.Label("nExBot v" .. version)
local workerVersionLabel = UI.Label("Rust worker offline")

function nExBot.setRustWorkerStatus(status)
  if status == "offline" then
    workerVersionLabel:setTooltip("This window is not connected to the Rust worker.")
    if configDir and g_resources and g_resources.readFileContents then
      local path = configDir .. "/rust-worker-version"
      if g_resources.fileExists(path) then
        local ok, reported = pcall(g_resources.readFileContents, path)
        if ok and type(reported) == "string" and #reported <= 65 then
          local installed = reported:match("^([0-9][0-9A-Za-z%.+%-]*)\n$")
          if installed then status = "v" .. installed end
        end
      end
    end
  else
    workerVersionLabel:setTooltip("This window is connected to the Rust worker.")
  end
  workerVersionLabel:setText("Rust worker " .. status)
end

nExBot.setRustWorkerStatus("offline")

local discordBtn = UI.Button("Join our Discord", function()
  g_platform.openUrl("https://discord.gg/qKasgMN7gG")
end)
if discordBtn then
  discordBtn:setTooltip("Join the nExBot Discord community for help, updates, and configs.")
end

UI.Separator()
