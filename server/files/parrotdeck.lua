-- ParrotDeck: remote-session overrides on top of the stock Parrot Cyberpunk config.
-- There is no GPU on the droplet, so expensive effects are off and the frame rate is capped.
hl.config({
    decoration = {
        blur = { enabled = false },
        shadow = { enabled = false },
        rounding = 6,
    },
    animations = { enabled = false },
})

-- deck-output creates HEADLESS-DECK, drops this marker and reloads the config:
-- from then on the physical (virtual VGA) outputs are off and only ours is drawn.
hl.monitor({ output = "HEADLESS-DECK", mode = "1600x900@30", position = "0x0", scale = 1 })
local marker = io.open((os.getenv("XDG_RUNTIME_DIR") or "/run") .. "/parrotdeck-headless", "r")
if marker then
    marker:close()
    for _, name in ipairs({ "Virtual-1", "Virtual-2", "VGA-1", "None-1", "Unknown-1" }) do
        hl.monitor({ output = name, disabled = true })
    end
end
